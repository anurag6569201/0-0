import AppKit
import Combine
import SceneKit

/// What the pet wears, and the change from one outfit to the next.
final class Wardrobe: ObservableObject {
    static let shared = Wardrobe()

    /// Who wears it.
    @Published private(set) var figure: Figure
    @Published private(set) var current: Outfit
    /// The outfit people put together themselves.
    @Published var custom: Outfit {
        didSet {
            guard custom != oldValue else { return }
            // It also changes when someone else comes on.
            guard !isSwitching else { return }
            memory?.set(try? JSONEncoder().encode(custom), forKey: key("customOutfit"))
            wear(custom, takesTime: false)
        }
    }

    /// What it has on over that, and the colours of all accessories that are not the usual ones.
    @Published private(set) var accessories: Set<Accessory>
    @Published private(set) var accessoryColors: [Accessory: UInt32]

    private var worn: [Accessory: WornAccessory] = [:]
    private var warmUpFrames = 0
    private var isSwitching = false
    private var materials: [String: SCNMaterial] = [:]
    /// The texture each character has on.
    private var textures: [String: MTLTexture] = [:]
    /// Who is on stage. Used on the renderer's side, a moment behind `figure`.
    private var onStage = Figure.jackie
    /// Someone who is ready to come on, with their clothes.
    private var arriving: (figure: Figure, texture: MTLTexture, hurries: Bool)?
    private var switchTime: CGFloat?
    private var painting: Task<Void, Never>?
    private var wanted: (outfit: Outfit, takesTime: Bool)?
    /// Handed over to the renderer, which puts it on between two frames.
    private var next: (figure: Figure, texture: MTLTexture, takesTime: Bool)?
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
        let last = memory?.string(forKey: "figure")
        let figure = Figure.all.first { $0.id == last && $0.isInstalled } ?? .jackie
        self.figure = figure
        let custom = Self.savedCustom(of: figure, in: memory)
        self.custom = custom
        accessories = Set((memory?.stringArray(forKey: "accessories") ?? []).compactMap(Accessory.init))
        let colors = memory?.dictionary(forKey: "accessoryColors") as? [String: Int] ?? [:]
        accessoryColors = Dictionary(uniqueKeysWithValues: colors.compactMap { name, color in Accessory(rawValue: name).map { ($0, UInt32(color)) } })
        current = Self.savedOutfit(of: figure, custom: custom, in: memory)
    }

    /// Every character remembers its own clothes.
    private static func key(_ name: String, _ figure: Figure) -> String { figure == .jackie ? name : "\(name).\(figure.id)" }
    private func key(_ name: String) -> String { Self.key(name, figure) }

    private static func savedOutfit(of figure: Figure, custom: Outfit, in memory: UserDefaults?) -> Outfit {
        let id = memory?.string(forKey: key("outfit", figure))
        return id == custom.id ? custom : figure.outfits.first { $0.id == id } ?? .original
    }

    private static func savedCustom(of figure: Figure, in memory: UserDefaults?) -> Outfit {
        memory?.data(forKey: key("customOutfit", figure)).flatMap { try? JSONDecoder().decode(Outfit.self, from: $0) } ?? firstCustom(of: figure)
    }

    static let customID = "custom"
    private static func firstCustom(of figure: Figure) -> Outfit {
        var outfit = figure.outfits[2]
        outfit.id = customID
        outfit.name = "My Outfit"
        return outfit
    }

    /// Gives a character's material what it takes to change clothes, and to come and go.
    func attach(to material: SCNMaterial, of figure: Figure) {
        materials[figure.id] = material
        material.shaderModifiers = [.surface: Self.changing]
        material.setValue(Float(-100_000), forKey: "line")
        material.setValue(Float(100_000), forKey: "ceiling")
        material.setValue(SCNMaterialProperty(contents: NSColor.white), forKey: "earlier")
        guard figure == .jackie, self.figure == .jackie else { return }
        if dressed(current) != .original, let texture = OutfitPainter.shared.paint(dressed(current), on: figure) {
            putOn(texture, figure)
            earlier(of: figure)?.contents = texture
        } else {
            // Everything a change needs is put to use once at the start, so the first one does not hold up a frame.
            Task {
                let texture = await Task.detached(priority: .userInitiated) { OutfitPainter.shared.paint(.original, on: figure) }.value
                guard let texture, textures[figure.id] == nil, next == nil else { return }
                earlier(of: figure)?.contents = texture
                next = (figure, texture, false)
            }
        }
    }

    private func earlier(of figure: Figure) -> SCNMaterialProperty? { materials[figure.id]?.value(forKey: "earlier") as? SCNMaterialProperty }

    private func putOn(_ texture: MTLTexture, _ figure: Figure) {
        textures[figure.id] = texture
        materials[figure.id]?.diffuse.contents = texture
    }

    // MARK: Characters

    /// Has someone else come on.
    func choose(_ figure: Figure, hurries: Bool = false) {
        guard figure != self.figure || hurries, figure.isInstalled else { return }
        if figure != self.figure {
            isSwitching = true
            self.figure = figure
            custom = Self.savedCustom(of: figure, in: memory)
            current = Self.savedOutfit(of: figure, custom: custom, in: memory)
            isSwitching = false
            memory?.set(figure.id, forKey: "figure")
        }
        Task {
            guard await PetController.shared.prepare(figure), self.figure == figure else { return }
            let outfit = dressed(current)
            let texture = await Task.detached(priority: .userInitiated) { OutfitPainter.shared.paint(outfit, on: figure) }.value
            // Someone may have been chosen after that.
            if let texture, self.figure == figure { arriving = (figure, texture, hurries) }
        }
    }

    // MARK: Accessories

    /// Makes the accessories to measure. Call while the character still stands the way it was modelled.
    func attachAccessories(to character: SCNNode) {
        guard let maker = AccessoryMaker(character: character) else { return }
        for kind in Accessory.allCases {
            guard let accessory = maker.make(kind) else { continue }
            accessory.setColor(color(of: kind))
            accessory.isWorn = accessories.contains(kind) && figure == .jackie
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
        worn[accessory]?.isWorn = isWorn && figure == .jackie
        // Nobody wears two pairs of glasses.
        if accessory == .sunglasses { wear(current) }
    }

    /// The outfit without what an accessory takes the place of.
    private func dressed(_ outfit: Outfit) -> Outfit {
        guard figure == .jackie, accessories.contains(.sunglasses) else { return outfit }
        var outfit = outfit
        outfit.cloths[.goggles] = Cloth.none
        outfit.cloths[.lenses] = Cloth.none
        return outfit
    }

    func wear(_ outfit: Outfit, takesTime: Bool = true) {
        current = outfit
        memory?.set(outfit.id, forKey: key("outfit"))
        wanted = (dressed(outfit), takesTime)
        guard painting == nil else { return }
        // Only ever the latest one, however fast someone drags a colour about.
        painting = Task {
            while let now = wanted {
                wanted = nil
                let figure = figure, needsOld = textures[figure.id] == nil
                let (old, new) = await Task.detached(priority: .userInitiated) {
                    (needsOld ? OutfitPainter.shared.paint(.original, on: figure) : nil, OutfitPainter.shared.paint(now.outfit, on: figure))
                }.value
                if let old, textures[figure.id] == nil { textures[figure.id] = old }
                if let new { next = (figure, new, now.takesTime) }
            }
            painting = nil
        }
    }

    func surprise() {
        if let outfit = figure.outfits.filter({ $0.id != current.id }).randomElement() { wear(outfit) }
    }

    /// Call once per frame, with the heights of the pet's feet and the top of its head on screen.
    func advance(deltaTime: CGFloat, feet: CGFloat, head: CGFloat) {
        if warmUpFrames > 0 {
            warmUpFrames -= 1
            if warmUpFrames == 0 { for accessory in worn.values { accessory.warmUp(false) } }
        } else {
            for accessory in worn.values { accessory.advance(deltaTime: deltaTime, feet: feet, head: head) }
        }
        advanceSwitch(deltaTime: deltaTime, feet: feet, head: head)
        // Clothes for someone who has not come on yet are put on straight away.
        if let next, next.figure != onStage {
            self.next = nil
            if arriving?.figure == next.figure { arriving?.texture = next.texture } else { putOn(next.texture, next.figure) }
        }
        guard let material = materials[onStage.id] else { return }
        if let next, changeTime == nil, switchTime == nil {
            self.next = nil
            if next.takesTime, let shown = textures[onStage.id] {
                earlier(of: onStage)?.contents = shown
                changeTime = 0
                admireTime = 1.9
            }
            putOn(next.texture, onStage)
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

    /// Call once per frame when the body is in its final position.
    func flow(scale: CGFloat, floor: CGFloat, deltaTime: CGFloat) {
        worn[.scarf]?.flow(scale: scale, floor: floor, bag: accessories.contains(.backpack), deltaTime: deltaTime)
    }

    private let leaving: CGFloat = 0.28, coming: CGFloat = 0.5

    /// One goes from the head down, the other comes from the feet up.
    private func advanceSwitch(deltaTime: CGFloat, feet: CGFloat, head: CGFloat) {
        if switchTime == nil, let arriving, changeTime == nil { switchTime = arriving.hurries ? leaving : 0 }
        guard var time = switchTime else { return }
        time += deltaTime
        let height = head - feet
        if time < leaving {
            let share = time / leaving
            materials[onStage.id]?.setValue(Float(head + height * 0.2 - height * 1.25 * share * share), forKey: "ceiling")
        } else {
            if let arriving {
                self.arriving = nil
                materials[onStage.id]?.setValue(Float(100_000), forKey: "ceiling")
                putOn(arriving.texture, arriving.figure)
                earlier(of: arriving.figure)?.contents = arriving.texture
                onStage = arriving.figure
                PetController.shared.appear(as: onStage)
                for (kind, accessory) in worn {
                    accessory.isWorn = onStage == .jackie && accessories.contains(kind)
                    if onStage != .jackie { accessory.vanish() }
                }
            }
            let share = min((time - leaving) / coming, 1), eased = 1 - (1 - share) * (1 - share)
            materials[onStage.id]?.setValue(Float(share >= 1 ? 100_000 : feet + height * 1.25 * eased), forKey: "ceiling")
        }
        switchTime = time >= leaving + coming ? nil : time
    }

    private static let changing = """
    #pragma arguments
    float line;
    float ceiling;
    texture2d<float> earlier;
    #pragma body
    float height = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
    if (height > ceiling - 60.0) {
        // Comes apart into fine grains towards the edge.
        float2 grain = floor(in.fragmentPosition.xy / 2.0);
        if (height + fract(sin(dot(grain, float2(12.9898, 78.233))) * 43758.5453) * 60.0 > ceiling) { discard_fragment(); }
    }
    if (height < line + 14.0) {
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
        float4 old = earlier.sample(smooth, _surface.diffuseTexcoord);
        _surface.diffuse = mix(old, _surface.diffuse, smoothstep(line - 14.0, line + 14.0, height));
    }
    // What the pet does not wear is not there.
    if (_surface.diffuse.a < 0.35) { discard_fragment(); }
    _surface.diffuse.a = 1.0;
    """
}
