import AppKit
import Combine
import SceneKit

/// What the pet wears, and the change from one outfit to the next.
final class Wardrobe: ObservableObject {
    static let shared = Wardrobe()

    @Published private(set) var current: Outfit
    /// The outfit people put together themselves.
    @Published var custom: Outfit {
        didSet {
            guard custom != oldValue else { return }
            memory?.set(try? JSONEncoder().encode(custom), forKey: "customOutfit")
            wear(custom, takesTime: false)
        }
    }

    /// What it has on over that, and the colours of all accessories that are not the usual ones.
    @Published private(set) var accessories: Set<Accessory>
    @Published private(set) var accessoryColors: [Accessory: UInt32]

    private var worn: [Accessory: WornAccessory] = [:]
    private var warmUpFrames = 0
    private weak var material: SCNMaterial?
    private var shown: MTLTexture?
    private var painting: Task<Void, Never>?
    private var wanted: (outfit: Outfit, takesTime: Bool)?
    /// Handed over to the renderer, which puts it on between two frames.
    private var next: (texture: MTLTexture, takesTime: Bool)?
    /// Seconds since the change began. Nil when there is none.
    private var changeTime: CGFloat?
    private let changeDuration: CGFloat = 0.75

    /// True while the pet changes, and just after.
    private(set) var isAdmiring = false
    private var admireTime: CGFloat = 0

    /// Where the choice is kept. Test runs start in the original clothes and leave no trace.
    private let memory: UserDefaults?

    private init() {
        #if DEBUG
        memory = CommandLine.arguments.contains { ["--film", "--wardrobe-picture", "--sweep", "--snapshots"].contains($0) } ? nil : .standard
        #else
        memory = .standard
        #endif
        let saved = memory?.data(forKey: "customOutfit").flatMap { try? JSONDecoder().decode(Outfit.self, from: $0) }
        let custom = saved ?? Self.firstCustom
        self.custom = custom
        accessories = Set((memory?.stringArray(forKey: "accessories") ?? []).compactMap(Accessory.init))
        let colors = memory?.dictionary(forKey: "accessoryColors") as? [String: Int] ?? [:]
        accessoryColors = Dictionary(uniqueKeysWithValues: colors.compactMap { name, color in Accessory(rawValue: name).map { ($0, UInt32(color)) } })
        let id = memory?.string(forKey: "outfit")
        current = id == custom.id ? custom : Outfit.all.first { $0.id == id } ?? .original
    }

    static let customID = "custom"
    private static var firstCustom: Outfit {
        var outfit = Outfit.all[2]
        outfit.id = customID
        outfit.name = "My Outfit"
        return outfit
    }

    /// Gives the pet's material the outfit from last time.
    func attach(to material: SCNMaterial) {
        self.material = material
        material.shaderModifiers = [.surface: Self.changing]
        material.setValue(Float(-100_000), forKey: "line")
        let nothing = SCNMaterialProperty(contents: NSColor.white)
        material.setValue(nothing, forKey: "earlier")
        if dressed(current) != .original, let texture = OutfitPainter.shared.paint(dressed(current)) {
            shown = texture
            material.diffuse.contents = texture
            nothing.contents = texture
        } else {
            // Everything a change needs is put to use once at the start, so the first one does not hold up a frame.
            Task {
                let texture = await Task.detached(priority: .userInitiated) { OutfitPainter.shared.paint(.original) }.value
                guard let texture, shown == nil, next == nil else { return }
                nothing.contents = texture
                next = (texture, false)
            }
        }
    }

    // MARK: Accessories

    /// Makes the accessories to measure. Call while the character still stands the way it was modelled.
    func attachAccessories(to character: SCNNode) {
        guard let maker = AccessoryMaker(character: character) else { return }
        for kind in Accessory.allCases {
            guard let accessory = maker.make(kind) else { continue }
            accessory.setColor(color(of: kind))
            accessory.isWorn = accessories.contains(kind)
            accessory.warmUp(true)
            worn[kind] = accessory
        }
        warmUpFrames = 3
    }

    func color(of accessory: Accessory) -> UInt32 { accessoryColors[accessory] ?? accessory.usualColor }

    func setColor(_ color: UInt32, of accessory: Accessory) {
        accessoryColors[accessory] = color
        worn[accessory]?.setColor(color)
        memory?.set(Dictionary(uniqueKeysWithValues: accessoryColors.map { ($0.key.rawValue, Int($0.value)) }), forKey: "accessoryColors")
    }

    func setWorn(_ isWorn: Bool, _ accessory: Accessory) {
        if isWorn { accessories.insert(accessory) } else { accessories.remove(accessory) }
        memory?.set(accessories.map(\.rawValue).sorted(), forKey: "accessories")
        worn[accessory]?.isWorn = isWorn
        // Nobody wears two pairs of glasses.
        if accessory == .sunglasses { wear(current) }
    }

    /// The outfit without what an accessory takes the place of.
    private func dressed(_ outfit: Outfit) -> Outfit {
        guard accessories.contains(.sunglasses) else { return outfit }
        var outfit = outfit
        outfit.cloths[.goggles] = Cloth.none
        outfit.cloths[.lenses] = Cloth.none
        return outfit
    }

    func wear(_ outfit: Outfit, takesTime: Bool = true) {
        current = outfit
        memory?.set(outfit.id, forKey: "outfit")
        wanted = (dressed(outfit), takesTime)
        guard painting == nil else { return }
        // Only ever the latest one, however fast someone drags a colour about.
        painting = Task {
            while let now = wanted {
                wanted = nil
                let needsOld = shown == nil
                let (old, new) = await Task.detached(priority: .userInitiated) {
                    (needsOld ? OutfitPainter.shared.paint(.original) : nil, OutfitPainter.shared.paint(now.outfit))
                }.value
                if let old { shown = old }
                if let new { next = (new, now.takesTime) }
            }
            painting = nil
        }
    }

    func surprise() {
        if let outfit = Outfit.all.filter({ $0.id != current.id }).randomElement() { wear(outfit) }
    }

    /// Call once per frame, with the heights of the pet's feet and the top of its head on screen.
    func advance(deltaTime: CGFloat, feet: CGFloat, head: CGFloat) {
        guard let material else { return }
        if warmUpFrames > 0 {
            warmUpFrames -= 1
            if warmUpFrames == 0 { for accessory in worn.values { accessory.warmUp(false) } }
        } else {
            for accessory in worn.values { accessory.advance(deltaTime: deltaTime, feet: feet, head: head) }
        }
        if let next, changeTime == nil {
            self.next = nil
            if next.takesTime, let shown {
                (material.value(forKey: "earlier") as? SCNMaterialProperty)?.contents = shown
                changeTime = 0
                admireTime = 1.9
            }
            shown = next.texture
            material.diffuse.contents = next.texture
        }
        admireTime = max(admireTime - deltaTime, 0)
        isAdmiring = admireTime > 0
        guard var time = changeTime else { return }
        let share = min(time / changeDuration, 1), eased = share * share * (3 - 2 * share), edge = (head - feet) * 0.12
        // The new clothes come down over the old ones.
        material.setValue(Float(share >= 1 ? -100_000 : head + edge - (head - feet + edge * 2) * eased), forKey: "line")
        time += deltaTime
        changeTime = share >= 1 ? nil : time
    }

    private static let changing = """
    #pragma arguments
    float line;
    texture2d<float> earlier;
    #pragma body
    float height = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
    if (height < line + 14.0) {
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
        float4 old = earlier.sample(smooth, _surface.diffuseTexcoord);
        _surface.diffuse = mix(old, _surface.diffuse, smoothstep(line - 14.0, line + 14.0, height));
    }
    // What the pet does not wear is not there.
    if (_surface.diffuse.a < 0.5) { discard_fragment(); }
    _surface.diffuse.a = 1.0;
    """
}
