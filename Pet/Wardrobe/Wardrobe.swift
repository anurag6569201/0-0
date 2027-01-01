import AppKit
import Combine
import SceneKit

/// What the pet wears, who the pet is, and the smooth transitions between outfits and characters.
final class Wardrobe: ObservableObject {
    static let shared = Wardrobe()

    /// Who wears it.
    @Published private(set) var figure: Figure
    @Published private(set) var current: Outfit
    /// The outfit people put together themselves.
    @Published var custom: Outfit {
        didSet {
            guard custom != oldValue else { return }
            guard !isSwitching else { return }
            memory?.set(try? JSONEncoder().encode(custom), forKey: key("customOutfit"))
            wear(custom, takesTime: false)
        }
    }

    /// Accessories worn over any character's outfit, and their custom colours.
    @Published private(set) var accessories: Set<Accessory>
    @Published private(set) var accessoryColors: [Accessory: UInt32]

    private var worn: [Accessory: WornAccessory] = [:]
    private var costumes: [String: WornCostume] = [:]
    private var characterMorpher: SCNMorpher?
    private var warmUpFrames = 0
    private var isSwitching = false
    /// By character. Those without a body of their own share Jackie's.
    private var materials: [String: SCNMaterial] = [:]
    /// Latest painted texture per character.
    private var textures: [String: MTLTexture] = [:]
    /// The texture shown at the moment.
    private var activeTexture: MTLTexture?
    /// Who is currently on stage on the renderer's side.
    private var onStage = Figure.jackie
    /// Someone ready to come on stage with their painted outfit.
    private var arriving: (figure: Figure, outfit: Outfit, texture: MTLTexture, hurries: Bool)?
    private var switchTime: CGFloat?
    private var painting: Task<Void, Never>?
    private var wanted: (figure: Figure, outfit: Outfit, rawOutfit: Outfit, takesTime: Bool)?
    /// Handed over to the renderer, which puts it on between two frames.
    private var next: (figure: Figure, outfit: Outfit, texture: MTLTexture, takesTime: Bool)?
    /// Seconds since an outfit wipe began. Nil when idle.
    private var changeTime: CGFloat?
    private let changeDuration: CGFloat = 0.75

    /// True while the pet changes clothes, and just after.
    private(set) var isAdmiring = false
    private var admireTime: CGFloat = 0

    /// Persistent storage (disabled during automated test/film runs).
    private let memory: UserDefaults?

    private init() {
        #if DEBUG
        memory = CommandLine.arguments.contains {
            ["--film", "--wardrobe-picture", "--make-wardrobe-cards", "--sweep", "--snapshots"].contains($0)
        } ? nil : .standard
        #else
        memory = .standard
        #endif
        let last = memory?.string(forKey: "figure")
        let figure = Figure.all.first { $0.id == last && $0.isInstalled } ?? .jackie
        self.figure = figure
        self.onStage = figure
        let custom = Self.savedCustom(of: figure, in: memory)
        self.custom = custom
        accessories = Set((memory?.stringArray(forKey: "accessories") ?? []).compactMap(Accessory.init))
        let colors = memory?.dictionary(forKey: "accessoryColors") as? [String: Int] ?? [:]
        accessoryColors = Dictionary(uniqueKeysWithValues: colors.compactMap { name, color in
            Accessory(rawValue: name).map { ($0, UInt32(color)) }
        })
        current = Self.savedOutfit(of: figure, custom: custom, in: memory)
    }

    /// Every character remembers its own clothes.
    private static func key(_ name: String, _ figure: Figure) -> String {
        figure == .jackie ? name : "\(name).\(figure.id)"
    }
    private func key(_ name: String) -> String { Self.key(name, figure) }

    private static func savedOutfit(of figure: Figure, custom: Outfit, in memory: UserDefaults?) -> Outfit {
        let id = memory?.string(forKey: key("outfit", figure))
        if id == custom.id { return custom }
        return figure.outfits.first { $0.id == id } ?? figure.outfits[0]
    }

    private static func savedCustom(of figure: Figure, in memory: UserDefaults?) -> Outfit {
        memory?.data(forKey: key("customOutfit", figure)).flatMap { try? JSONDecoder().decode(Outfit.self, from: $0) }
            ?? firstCustom(of: figure)
    }

    /// What somebody has put together for this character, if they have.
    static func own(of figure: Figure) -> Outfit? {
        UserDefaults.standard.data(forKey: key("customOutfit", figure)).flatMap { try? JSONDecoder().decode(Outfit.self, from: $0) }
    }

    static let customID = "custom"
    private static func firstCustom(of figure: Figure) -> Outfit {
        var outfit = figure.outfits[min(2, figure.outfits.count - 1)]
        outfit.id = customID
        outfit.name = "My Outfit"
        return outfit
    }

    /// Attaches the cloth-wipe and grain-dissolve surface shader to a character's material.
    func attach(to material: SCNMaterial, of owner: Figure = .jackie) {
        materials[owner.id] = material
        material.shaderModifiers = [.surface: Self.changing]
        material.setValue(Float(-100_000), forKey: "line")
        material.setValue(Float(100_000), forKey: "ceiling")
        material.setValue(SCNMaterialProperty(contents: NSColor.white), forKey: "earlier")
        guard owner == .jackie else { return }
        if figure.hasOwnBody {
            // Comes on as soon as the body is there. See `PetController`.
            onStage = .jackie
            return
        }
        onStage = figure
        let initial = dressed(current, for: figure)
        if figure != .jackie || initial != .original,
           let texture = OutfitPainter.shared.paint(initial, on: figure) {
            putOn(texture, figure)
            earlier(of: figure)?.contents = texture
        } else {
            let startFigure = figure
            let startOutfit = current
            Task {
                let texture = await Task.detached(priority: .userInitiated) {
                    OutfitPainter.shared.paint(.original, on: startFigure)
                }.value
                guard let texture, textures[startFigure.id] == nil, next == nil else { return }
                earlier(of: startFigure)?.contents = texture
                next = (startFigure, startOutfit, texture, false)
            }
        }
    }

    private func material(of figure: Figure) -> SCNMaterial? {
        materials[figure.hasOwnBody ? figure.id : Figure.jackie.id]
    }

    private func earlier(of figure: Figure) -> SCNMaterialProperty? {
        material(of: figure)?.value(forKey: "earlier") as? SCNMaterialProperty
    }

    private func putOn(_ texture: MTLTexture, _ figure: Figure) {
        textures[figure.id] = texture
        activeTexture = texture
        material(of: figure)?.diffuse.contents = texture
    }

    // MARK: - Characters

    /// True once whoever was chosen last is on stage.
    var isSettled: Bool { onStage == figure && arriving == nil && switchTime == nil }

    /// Switches to another character on the shared rig.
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
        let chosenOutfit = current
        let paintedOutfit = dressed(chosenOutfit, for: figure)
        if materials.isEmpty {
            onStage = figure
            return
        }
        Task {
            guard await PetController.shared.prepare(figure), self.figure == figure else { return }
            let texture = await Task.detached(priority: .userInitiated) {
                OutfitPainter.shared.paint(paintedOutfit, on: figure)
            }.value
            if let texture, self.figure == figure {
                arriving = (figure, chosenOutfit, texture, hurries)
            }
        }
    }

    // MARK: - Accessories & Sculpted Character Costumes

    /// Builds custom-fitted accessories, 3D body/face morph targets, and per-character costumes onto Jackie's mesh.
    func attachAccessories(to character: SCNNode) {
        if let baseGeo = character.geometry {
            let targets = Figure.morphed.compactMap { BodySculpt.morphTarget(from: baseGeo, for: $0, macroOnly: false) }
            if !targets.isEmpty, targets.count == Figure.morphed.count {
                let morpher = SCNMorpher()
                morpher.targets = targets
                character.morpher = morpher
                characterMorpher = morpher
            }
        }
        if let maker = AccessoryMaker(character: character) {
            for kind in Accessory.allCases {
                guard let accessory = maker.make(kind) else { continue }
                accessory.setColor(color(of: kind))
                accessory.isWorn = accessories.contains(kind) && !figure.hasOwnBody
                accessory.warmUp(true)
                worn[kind] = accessory
            }
        }
        if let costumeMaker = CostumeMaker(character: character) {
            for candidate in Figure.all where !candidate.hasOwnBody {
                guard let costume = costumeMaker.make(for: candidate) else { continue }
                let initialOutfit = candidate == figure ? current : candidate.outfits[0]
                costume.updateColors(for: initialOutfit)
                let active = candidate == figure
                costume.setVisible(active, accessories: accessories)
                if !active { costume.warmUp(true) }
                costumes[candidate.id] = costume
            }
        }
        applyMorph(for: figure)
        warmUpFrames = 3
    }

    private func applyMorph(for target: Figure) {
        let activeIndex = target.morphIndex
        if let characterMorpher {
            for idx in 0..<characterMorpher.targets.count {
                characterMorpher.setWeight(activeIndex == idx ? 1.0 : 0.0, forTargetAt: idx)
            }
        }
        for accessory in worn.values {
            accessory.setMorph(for: target)
        }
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
        worn[accessory]?.isWorn = isWorn && !figure.hasOwnBody
        for costume in costumes.values { costume.updateAccessories(accessories) }
        // Nobody wears two pairs of glasses.
        if accessory == .sunglasses { wear(current, takesTime: false) }
    }

    /// Removes base goggles/lenses whenever 3D sunglasses are worn.
    private func dressed(_ outfit: Outfit, for figure: Figure) -> Outfit {
        // The accessories are made to measure for Jackie's body.
        guard !figure.hasOwnBody, accessories.contains(.sunglasses) else { return outfit }
        var outfit = outfit
        outfit.cloths[.goggles] = Cloth.none
        outfit.cloths[.lenses] = Cloth.none
        return outfit
    }

    func wear(_ outfit: Outfit, takesTime: Bool = true) {
        current = outfit
        memory?.set(outfit.id, forKey: key("outfit"))
        wanted = (figure, dressed(outfit, for: figure), outfit, takesTime)
        guard painting == nil else { return }
        painting = Task {
            while let now = wanted {
                wanted = nil
                let targetFigure = now.figure
                let needsOld = textures[targetFigure.id] == nil
                let baseDefault = dressed(targetFigure.outfits[0], for: targetFigure)
                let (old, new) = await Task.detached(priority: .userInitiated) {
                    (
                        needsOld ? OutfitPainter.shared.paint(baseDefault, on: targetFigure) : nil,
                        OutfitPainter.shared.paint(now.outfit, on: targetFigure)
                    )
                }.value
                if let old, textures[targetFigure.id] == nil { textures[targetFigure.id] = old }
                if let new { next = (targetFigure, now.rawOutfit, new, now.takesTime) }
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
            if warmUpFrames == 0 {
                for accessory in worn.values { accessory.warmUp(false) }
                for costume in costumes.values { costume.warmUp(false) }
            }
        } else {
            for accessory in worn.values { accessory.advance(deltaTime: deltaTime, feet: feet, head: head) }
        }
        advanceSwitch(deltaTime: deltaTime, feet: feet, head: head)

        // Clothes painted for someone who has not arrived on stage yet wait with them.
        if let next, next.figure != onStage {
            self.next = nil
            if arriving?.figure == next.figure {
                arriving?.texture = next.texture
                arriving?.outfit = next.outfit
            } else {
                textures[next.figure.id] = next.texture
                costumes[next.figure.id]?.updateColors(for: next.outfit)
            }
        }
        guard let material = material(of: onStage) else { return }
        if let next, next.figure == onStage, changeTime == nil, switchTime == nil {
            self.next = nil
            if next.takesTime, let shown = activeTexture ?? textures[onStage.id] {
                earlier(of: onStage)?.contents = shown
                changeTime = 0
                admireTime = 1.9
            }
            putOn(next.texture, onStage)
            costumes[onStage.id]?.updateColors(for: next.outfit)
        }
        admireTime = max(admireTime - deltaTime, 0)
        isAdmiring = admireTime > 0
        guard var time = changeTime else { return }
        let share = min(time / changeDuration, 1), eased = share * share * (3 - 2 * share), edge = (head - feet) * 0.12
        material.setValue(Float(share >= 1 ? -100_000 : head + edge - (head - feet + edge * 2) * eased), forKey: "line")
        time += deltaTime
        changeTime = share >= 1 ? nil : time
    }

    /// Advances cloth physics for the scarf and any active character streamers (headband tails, martial sashes).
    func flow(scale: CGFloat, floor: CGFloat, deltaTime: CGFloat) {
        let hasBag = accessories.contains(.backpack)
        worn[.scarf]?.flow(scale: scale, floor: floor, bag: hasBag, deltaTime: deltaTime)
        costumes[onStage.id]?.flow(scale: scale, floor: floor, bag: hasBag, deltaTime: deltaTime)
    }

    private let leaving: CGFloat = 0.28, coming: CGFloat = 0.5

    /// Dissolves the outgoing character head-to-toe and materializes the incoming character toe-to-head.
    private func advanceSwitch(deltaTime: CGFloat, feet: CGFloat, head: CGFloat) {
        if switchTime == nil, let arriving, changeTime == nil {
            switchTime = arriving.hurries ? (leaving + coming) : 0
        }
        guard var time = switchTime else { return }
        time += deltaTime
        let height = head - feet
        if time < leaving {
            let share = time / leaving
            let ceiling = Float(head + height * 0.2 - height * 1.25 * share * share)
            material(of: onStage)?.setValue(ceiling, forKey: "ceiling")
            costumes[onStage.id]?.setCeiling(ceiling)
        } else {
            if let arriving {
                self.arriving = nil
                material(of: onStage)?.setValue(Float(100_000), forKey: "ceiling")
                costumes[onStage.id]?.setCeiling(100_000)
                costumes[onStage.id]?.setVisible(false, accessories: accessories)
                onStage = arriving.figure
                applyMorph(for: onStage)
                putOn(arriving.texture, arriving.figure)
                earlier(of: arriving.figure)?.contents = arriving.texture
                costumes[onStage.id]?.updateColors(for: arriving.outfit)
                costumes[onStage.id]?.setVisible(true, accessories: accessories)
                PetController.shared.appear(as: onStage)
                for (kind, accessory) in worn {
                    accessory.isWorn = !onStage.hasOwnBody && accessories.contains(kind)
                    if onStage.hasOwnBody { accessory.vanish() }
                }
            }
            let share = min((time - leaving) / coming, 1), eased = 1 - (1 - share) * (1 - share)
            let ceiling = Float(share >= 1 ? 100_000 : feet + height * 1.25 * eased)
            material(of: onStage)?.setValue(ceiling, forKey: "ceiling")
            costumes[onStage.id]?.setCeiling(ceiling)
        }
        if time >= leaving + coming {
            material(of: onStage)?.setValue(Float(100_000), forKey: "ceiling")
            costumes[onStage.id]?.setCeiling(100_000)
            switchTime = nil
        } else {
            switchTime = time
        }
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
