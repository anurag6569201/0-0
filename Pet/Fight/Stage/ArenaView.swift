import AppKit
import SceneKit
import simd

/// Draws everything in the arena that is not a fighter: tiles, and whatever the powers bring along.
///
/// The match decides where things are. This only gives them a body, and lets them leave in a believable way once the match
/// has forgotten about them.
final class ArenaView {
    private let scene: SCNScene
    private let scale: Float
    private let size: CGSize
    private let effects: KickEffects
    private let figures: [FighterFigure]
    private let loadouts: [Fighter.Loadout]
    /// Pictures of the windows that are open, for when one comes down.
    var windows: [CGImage] = []

    private var things: [Int: SCNNode] = [:]
    private var falling: [Int: SCNNode] = [:]
    private var thrown: [Int: [SCNNode?]] = [:]
    /// The light an app throws on whoever is about to take it. Always there, because a new light would hold up the picture.
    private let glow = SCNLight(), glowNode = SCNNode()
    private var glowing = -1
    /// How slow time is for choosing, from 0 to 1, and seconds as they pass for whoever is watching.
    var focus: Float = 0
    var seconds = 0.0
    private var pages: [Int: SCNNode] = [:]
    private var banners: [Int: SCNNode] = [:]
    private var zones: [Int: ZoneView] = [:]
    private var wrecks: [FlyingWindow] = []
    private var pending: [Int: FlyingWindow] = [:]
    /// On their way out.
    private var leaving: [(node: SCNNode, time: CGFloat, length: CGFloat, step: (SCNNode, CGFloat) -> Void)] = []
    private var vaults: [SCNNode?] = [nil, nil]
    private var vaultShare: [Float] = [0, 0]
    private var balls: [SCNNode?] = [nil, nil]
    private var loads: [SCNNode?] = [nil, nil]
    private var shinNotes: [SCNNode] = []
    private var clock: CGFloat = 0
    /// How much nearer to the viewer either fighter is drawn. The replay shows them where they stand.
    private var shown = SolidStage.Scene(pictures: [])
    private var models: [String: SCNGeometry] = [:]
    /// Everything of a kind shares one material, which stays ready on the graphics card.
    private let looks = Looks()

    init(scene: SCNScene, scale: Float, size: CGSize, effects: KickEffects, figures: [FighterFigure], loadouts: [Fighter.Loadout]) {
        (self.scene, self.scale, self.size, self.effects, self.figures, self.loadouts) = (scene, scale, size, effects, figures, loadouts)
        // Made before the fight, so that nothing holds it up later.
        for loadout in loadouts { for slot in loadout.slots { _ = tile(slot) } }
        glow.type = .omni
        glow.intensity = 1
        glow.attenuationStartDistance = length(20)
        glow.attenuationEndDistance = length(150)
        glow.categoryBitMask = FightLighting.bodies
        glowNode.light = glow
        glowNode.position = SCNVector3(0, -length(300), 0)
        scene.rootNode.addChildNode(glowNode)
    }

    /// Shows one of everything these two can bring along, too small to be seen. The graphics card prepares each kind of thing the
    /// first time it is drawn, and in the middle of a fight that would hold up the picture.
    func warmUp(with others: [SCNGeometry] = []) {
        var shapes = others
        func add(_ node: SCNNode) { node.enumerateHierarchy { one, _ in if let shape = one.geometry { shapes.append(shape) } } }
        let brought = Set(loadouts.flatMap { $0.slots.map(\.power) }), powers = Set(loadouts.map(\.power))
        for loadout in loadouts { for slot in loadout.slots {
            if let material = shard(of: slot) { let piece = Glass.shard(Fracture.pane(size: CGSize(width: 2, height: 2)), size: CGSize(width: 2, height: 2)); piece.materials = [material]; shapes.append(piece) }
        } }
        if brought.contains(.meeting) { for index in 0..<3 { shapes.append(page(index)) } }
        if brought.contains(.pin) { add(pin()) }
        if brought.contains(.vault) { add(vaultDoor()) }
        if brought.contains(.tabs) { add(tabStack()) }
        if brought.contains(.notifications) { for loadout in loadouts where loadout.slots.contains(where: { $0.power == .notifications }) { for index in 0..<3 { shapes.append(banner(index, of: loadout)) } } }
        if powers.contains(.beachBall) { add(beachBall()) }
        for (power, kind) in [(AppPower.inbox, Arena.Zone.Kind.mail), (.sticky, .notes), (.trash, .trash)] where brought.contains(power) { shapes += ZoneView.shapes(kind, scale: CGFloat(scale), looks: looks) }
        shapes += models.values.compactMap { $0.copy() as? SCNGeometry }
        for number in 1...9 { for isNext in [false, true] { shapes.append(badge(number, isNext)) } }
        for shape in shapes {
            let size = max(shape.boundingBox.max.x - shape.boundingBox.min.x, shape.boundingBox.max.y - shape.boundingBox.min.y, 1)
            func sample(_ shape: SCNGeometry) -> SCNNode {
                let node = SCNNode(geometry: shape)
                node.position = SCNVector3(3, 3, -30)
                node.scale = SCNVector3(2 / size, 2 / size, 2 / size)
                return node
            }
            KickEffects.showBriefly(sample(shape), in: scene)
            // Two of a kind are drawn together, and throwing a shadow is different again.
            guard let twin = shape.copy() as? SCNGeometry else { continue }
            for _ in 0..<2 {
                let node = sample(twin)
                node.castsShadow = true
                scene.rootNode.addChildNode(node)
                node.runAction(.sequence([.wait(duration: 0.4), .removeFromParentNode()]))
            }
        }
    }

    /// What will be needed soon, for getting it ready in advance.
    var supplies: [Any] { Array(models.values) }

    private func at(_ place: simd_float3) -> SCNVector3 { SCNVector3(place.x * scale, place.y * scale, place.z * scale) }
    private func length(_ centimetres: CGFloat) -> CGFloat { centimetres * CGFloat(scale) }

    // MARK: Every picture

    /// `shown` is how the fighters have just been drawn.
    func show(_ arena: Arena, before: Arena, share: Float, fighters: [Fighter], shown: SolidStage.Scene, deltaTime: CGFloat) {
        clock += deltaTime
        self.shown = shown
        showThings(arena, before, share)
        showRings(arena, before, share)
        showDrops(arena)
        showBoards(arena, before, share)
        showBanners(arena, before, share)
        showZones(arena, deltaTime)
        showConditions(fighters, deltaTime)
        wrecks.removeAll { $0.update(deltaTime: deltaTime) }
        for n in leaving.indices {
            leaving[n].time += deltaTime
            leaving[n].step(leaving[n].node, min(leaving[n].time / leaving[n].length, 1))
        }
        leaving.removeAll { one in
            if one.time >= one.length { one.node.removeFromParentNode() }
            return one.time >= one.length
        }
    }

    /// Only what is solid, for looking at the end again.
    func showObjects(_ arena: Arena, before: Arena, share: Float, shown: SolidStage.Scene) {
        self.shown = shown
        showThings(arena, before, share)
        showRings(arena, before, share)
        showBanners(arena, before, share)
        showDrops(arena)
        showBoards(arena, before, share)
    }

    private func leave(_ node: SCNNode, in time: CGFloat, _ step: @escaping (SCNNode, CGFloat) -> Void) { leaving.append((node, 0, time, step)) }

    // MARK: Tiles

    /// An app's icon as a solid tile with rounded corners.
    private func tile(_ slot: AppSlot) -> SCNGeometry {
        if let known = models["tile \(slot.bundleID)"] { return known }
        let side = length(CGFloat(Arena.side)), path = NSBezierPath(roundedRect: CGRect(x: -side / 2, y: -side / 2, width: side, height: side), xRadius: side * 0.225, yRadius: side * 0.225)
        path.flatness = 0.2
        let shape = SCNShape(path: path, extrusionDepth: side * 0.15), picture = AppIcons.picture(of: slot)
        shape.chamferRadius = side * 0.018
        let front = ArenaArtwork.material(picture, roughness: 0.32), edge = ArenaArtwork.material(nil, color: Self.average(of: picture), roughness: 0.4)
        front.clearCoat.contents = NSNumber(value: 0.5)
        front.clearCoatRoughness.contents = NSNumber(value: 0.2)
        shape.materials = [front, front, edge, edge, edge]
        models["tile \(slot.bundleID)"] = shape
        return shape
    }

    private static func average(of picture: CGImage) -> NSColor {
        var pixel: [UInt8] = [0, 0, 0, 0]
        CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
            .draw(picture, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return NSColor(srgbRed: CGFloat(pixel[0]) / 255 * 0.72, green: CGFloat(pixel[1]) / 255 * 0.72, blue: CGFloat(pixel[2]) / 255 * 0.72, alpha: 1)
    }

    private func geometry(of thing: Thing) -> SCNGeometry? {
        guard case .tile(let owner, let index) = thing.kind, loadouts[owner].slots.indices.contains(index) else { return nil }
        return tile(loadouts[owner].slots[index])
    }

    private func showThings(_ arena: Arena, _ before: Arena, _ share: Float) {
        for thing in arena.things {
            let node = things[thing.id] ?? {
                let node = SCNNode(geometry: geometry(of: thing))
                node.castsShadow = true
                scene.rootNode.addChildNode(node)
                things[thing.id] = node
                return node
            }()
            // What somebody holds is where their hand is drawn.
            if let holder = thing.holder, let held = shown.held[holder] {
                node.position = at(held.place)
                node.simdOrientation = held.turn
                continue
            }
            let last = before.things.first { $0.id == thing.id } ?? thing
            node.position = at(simd_mix(last.place, thing.place, simd_float3(repeating: share)))
            node.simdOrientation = last.turn.toward(thing.turn, share)
        }
        for (id, node) in things where !arena.things.contains(where: { $0.id == id }) {
            node.removeFromParentNode()
            things[id] = nil
        }
    }

    // MARK: Out of the Dock

    private func showRings(_ arena: Arena, _ before: Arena, _ share: Float) {
        for one in arena.rings {
            let ring = before.rings.first { $0.id == one.id }.map { one.mixed(after: $0, share) } ?? one, slots = loadouts[one.by].slots
            let nodes = thrown[one.id] ?? one.slots.map { slot in
                guard slots.indices.contains(slot) else { return nil }
                let node = SCNNode(), body = SCNNode(geometry: tile(slots[slot])), number = SCNNode()
                body.castsShadow = true
                number.castsShadow = false
                // Never hidden by a head or a hand.
                number.renderingOrder = 50
                // On the lower corner, a little in front of the tile, and always upright.
                number.position = SCNVector3(length(6.4), -length(6.4), length(5))
                node.addChildNode(body)
                node.addChildNode(number)
                scene.rootNode.addChildNode(node)
                return node
            }
            thrown[one.id] = nodes
            for (n, node) in nodes.enumerated() {
                guard let node, let (place, turn) = ring.place(n) else { node?.isHidden = true; continue }
                let isNext = ring.isOpen && n == ring.cursor || n == ring.taken
                node.isHidden = false
                // The air moves them a little, each in its own time.
                let sway = Float(seconds) * 1.7 + Float(n) * 2.1, much = ring.isChoosing ? focus : 0
                node.position = at(place + simd_float3(0, 1.3 * sin(sway) * much, 0))
                node.childNodes[0].simdOrientation = simd_quatf(angle: 0.13 * sin(sway * 0.8) * much, axis: .up) * simd_quatf(angle: 0.09 * cos(sway) * much, axis: simd_float3(1, 0, 0)) * turn
                if isNext {
                    glowNode.position = node.position
                    if glowing != one.id * 16 + n { glowing = one.id * 16 + n; glow.color = Self.average(of: AppIcons.picture(of: slots[one.slots[n]])) }
                    glow.intensity = CGFloat(1 + 1900 * focus)
                }
                node.childNodes[1].isHidden = !ring.isChoosing
                if ring.isChoosing { node.childNodes[1].geometry = badge(n + 1, isNext) }
            }
        }
        if arena.rings.isEmpty, glow.intensity > 1 { glow.intensity = 1 }
        for (id, nodes) in thrown where !arena.rings.contains(where: { $0.id == id }) {
            nodes.forEach { $0?.removeFromParentNode() }
            thrown[id] = nil
        }
    }

    /// The key that takes an app, as a small round sign.
    private func badge(_ number: Int, _ isNext: Bool) -> SCNGeometry {
        let name = "badge \(number) \(isNext)"
        if let known = models[name] { return known }
        let side: CGFloat = 96, plane = SCNPlane(width: length(7), height: length(7)), material = SCNMaterial()
        material.diffuse.contents = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            (isNext ? NSColor(srgbRed: 1, green: 0.8, blue: 0.36, alpha: 1) : NSColor(white: 0.08, alpha: 0.92)).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 3)).fill()
            let text = NSAttributedString(string: "\(number)", attributes: [.font: NSFont.systemFont(ofSize: 60, weight: .bold), .foregroundColor: isNext ? NSColor.black : NSColor.white]), size = text.size()
            text.draw(at: CGPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2))
            return true
        }
        material.lightingModel = .constant
        material.blendMode = .alpha
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        plane.materials = [material]
        models[name] = plane
        return plane
    }

    private func shard(of slot: AppSlot) -> SCNMaterial? {
        looks.find("shard \(slot.bundleID)") { Glass.texture(KickArtwork.standardColors(AppIcons.picture(of: slot))).map { Glass.material($0, isPane: false) } }
    }

    /// A tile comes apart into pieces that still show what it was.
    func shatter(_ thing: Thing) {
        guard case .tile(let owner, let index) = thing.kind, loadouts[owner].slots.indices.contains(index), let material = shard(of: loadouts[owner].slots[index]) else { return }
        let side = length(CGFloat(Arena.side)), whole = CGSize(width: side, height: side), middle = at(thing.place)
        var dice = SystemRandomNumberGenerator()
        let (left, loose) = Fracture.shatter([Fracture.pane(size: whole)], by: Fracture.Impact(point: CGPoint(x: side * 0.1, y: side * 0.05), hole: side * 0.16, reach: side * 0.9), using: &dice)
        let gravity = CGFloat(981 * scale)
        for piece in left + loose where piece.area > 20 {
            let geometry = Glass.shard(piece, size: whole), center = piece.center
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry), away = CGPoint(x: center.x / side, y: center.y / side)
            effects.debris.add(
                GlassPane.Loose(node: node, center: center, corners: piece.outline.map { simd_float3(Float($0.x - center.x), Float($0.y - center.y), 0) }), owner: 7000 + thing.id,
                position: CGPoint(x: CGFloat(middle.x) + center.x, y: CGFloat(middle.y) + center.y),
                velocity: CGVector(dx: CGFloat(thing.velocity.x * scale) * 0.3 + away.x * 260 + .random(in: -60...60), dy: CGFloat(thing.velocity.y * scale) * 0.3 + away.y * 220 + .random(in: 40...170)),
                angle: 0, spin: simd_float3(.random(in: -7...7), .random(in: -7...7), .random(in: -6...6)), gravity: gravity
            )
        }
        let owner7 = 7000 + thing.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [effects] in effects.debris.clear(owner: owner7) }
    }

    // MARK: From above

    private func showDrops(_ arena: Arena) {
        for drop in arena.drops where drop.kind != .meeting {
            let node = falling[drop.id] ?? {
                let node = make(drop)
                scene.rootNode.addChildNode(node)
                falling[drop.id] = node
                return node
            }()
            guard drop.kind != .window || !drop.hasLanded else { node.isHidden = true; continue }
            // A pin comes down just behind them, so that nobody has to walk through it.
            node.position = at(simd_float3(drop.x, drop.above, drop.kind == .pin ? -52 : 0))
            // It swings a little before it lets go.
            node.eulerAngles.z = drop.time < Arena.Drop.hangs ? sin(CGFloat(drop.time) * 40) * 0.015 : 0
            if drop.hasLanded, drop.kind == .pin {
                // Stands quivering in the floor.
                node.eulerAngles.z = 0.06 + sin(CGFloat(drop.since) * 46) * 0.09 * exp(-CGFloat(drop.since) * 6)
            }
        }
        for (id, node) in falling where !arena.drops.contains(where: { $0.id == id }) {
            falling[id] = nil
            leave(node, in: 0.5) { $0.opacity = 1 - $1 }
        }
    }

    private func make(_ drop: Arena.Drop) -> SCNNode {
        drop.kind == .window ? window(drop) : pin()
    }

    private func pin() -> SCNNode {
        let node = SCNNode(), red = ArenaArtwork.material(nil, color: NSColor(srgbRed: 0.86, green: 0.16, blue: 0.13, alpha: 1), roughness: 0.22), steel = ArenaArtwork.material(nil, color: NSColor(white: 0.66, alpha: 1), roughness: 0.3, metalness: 0.9)
        let head = SCNSphere(radius: length(14))
        head.segmentCount = 48
        head.materials = [red]
        let ball = SCNNode(geometry: head)
        ball.position.y = length(66)
        let rod = SCNCone(topRadius: length(2), bottomRadius: length(0.35), height: length(56))
        rod.materials = [steel]
        let needle = SCNNode(geometry: rod)
        needle.position.y = length(25)
        node.addChildNode(ball)
        node.addChildNode(needle)
        return node
    }

    private func page(_ index: Int) -> SCNGeometry {
        let page = SCNBox(width: length(CGFloat(Board.width)), height: length(CGFloat(Board.height)), length: length(1.4), chamferRadius: 0), edge = looks.plain(0.9)
        let paper = looks.get("page \(index)") { ArenaArtwork.material(ArenaArtwork.calendarPage(index), roughness: 0.85) }
        page.materials = [paper, edge, paper, edge, edge, edge]
        return page
    }

    /// Pages from a calendar.
    private func showBoards(_ arena: Arena, _ before: Arena, _ share: Float) {
        for board in arena.boards {
            let node = pages[board.id] ?? {
                let node = SCNNode(), sheet = SCNNode(geometry: page(board.index))
                sheet.position.y = length(CGFloat(Board.height) / 2)
                sheet.castsShadow = true
                node.addChildNode(sheet)
                scene.rootNode.addChildNode(node)
                pages[board.id] = node
                return node
            }()
            let now = (before.boards.first { $0.id == board.id } ?? board).mixed(with: board, share)
            node.position = at(now.foot + simd_float3(0, 0.8 * abs(sin(now.tilt)), 0))
            node.simdOrientation = simd_quatf(angle: now.heading, axis: simd_float3(0, 1, 0)) * simd_quatf(angle: now.tilt, axis: simd_float3(1, 0, 0))
        }
        for (id, node) in pages where !arena.boards.contains(where: { $0.id == id }) {
            pages[id] = nil
            leave(node, in: 0.5) { $0.opacity = 1 - $1 }
        }
    }

    private func window(_ drop: Arena.Drop) -> SCNNode {
        let picture = windows.randomElement() ?? KickArtwork.standIn(size: CGSize(width: 620, height: 420), icon: nil, isDark: false, scale: 1)
        let wide = length(178), tall = wide * min(max(CGFloat(picture.height) / CGFloat(picture.width), 0.5), 0.85), node = SCNNode()
        let plane = SCNPlane(width: wide, height: tall)
        plane.materials = [KickArtwork.material(KickArtwork.standardColors(picture))]
        let pane = SCNNode(geometry: plane)
        pane.position = SCNVector3(0, tall / 2, length(-14))
        pane.renderingOrder = -20
        pane.castsShadow = true
        node.addChildNode(pane)
        // The glass gets ready while it is still falling.
        let lands = CGRect(x: CGFloat(drop.x * scale) - wide / 2, y: length(CGFloat(Arena.Drop.headHeight)), width: wide, height: tall)
        let flying = FlyingWindow(
            window: .likeness(id: 8000 + drop.id, frame: CGRect(x: lands.minX + size.width / 2, y: size.height - lands.maxY, width: wide, height: tall), picture: picture, screen: size), frame: lands, scene: scene,
            scale: CGFloat(scale), screen: CGRect(x: -size.width / 2, y: 0, width: size.width, height: size.height), effects: effects
        )
        flying.expectKick(at: CGPoint(x: lands.midX, y: lands.minY + 8))
        pending[drop.id] = flying
        return node
    }

    /// The window has come down on someone, or on the floor.
    func windowLands(near x: Float) {
        guard let (id, flying) = pending.min(by: { abs($0.value.frame.midX - CGFloat(x * scale)) < abs($1.value.frame.midX - CGFloat(x * scale)) }) else { return }
        pending[id] = nil
        falling[id]?.isHidden = true
        flying.kick(at: CGPoint(x: flying.frame.midX, y: flying.frame.minY + 8), direction: Bool.random() ? 0.3 : -0.3)
        wrecks.append(flying)
    }

    // MARK: Banners

    private func banner(_ index: Int, of loadout: Fighter.Loadout) -> SCNGeometry {
        let card = SCNBox(width: length(72), height: length(16), length: length(1.6), chamferRadius: length(0.5)), slot = loadout.slots.first { $0.power == .notifications }, edge = looks.plain(0.85)
        let face = looks.get("banner \(index) \(slot?.bundleID ?? "")") {
            let face = ArenaArtwork.material(ArenaArtwork.banner(index, icon: slot.map { AppIcons.picture(of: $0) }), roughness: 0.5)
            face.blendMode = .alpha
            return face
        }
        card.materials = [face, edge, face, edge, edge, edge]
        return card
    }

    private func showBanners(_ arena: Arena, _ before: Arena, _ share: Float) {
        for flyer in arena.flyers {
            let node = banners[flyer.id] ?? {
                let card = banner(flyer.index, of: loadouts[flyer.by])
                let node = SCNNode(geometry: card)
                scene.rootNode.addChildNode(node)
                banners[flyer.id] = node
                return node
            }()
            let last = before.flyers.first { $0.id == flyer.id } ?? flyer
            node.position = at(simd_mix(last.place, flyer.place, simd_float3(repeating: share)))
            let way = flyer.by == 0 ? 1.0 : -1.0
            node.eulerAngles = SCNVector3(CGFloat(flyer.tip) * 0.6, way * 0.35 * min(CGFloat(flyer.time) * 4, 1), -way * 0.16 - CGFloat(flyer.tip) * 0.8 * way)
            node.opacity = min(CGFloat(flyer.time) / 0.08, 1)
        }
        for (id, node) in banners where !arena.flyers.contains(where: { $0.id == id }) {
            banners[id] = nil
            leave(node, in: 0.25) { $0.opacity = 1 - $1 }
        }
    }

    // MARK: On the floor

    private func showZones(_ arena: Arena, _ deltaTime: CGFloat) {
        for zone in arena.zones {
            let view = zones[zone.id] ?? {
                let view = ZoneView(zone, scene: scene, scale: CGFloat(scale), looks: looks)
                zones[zone.id] = view
                return view
            }()
            view.advance(deltaTime, time: CGFloat(zone.time))
        }
        for (id, view) in zones where !arena.zones.contains(where: { $0.id == id }) {
            zones[id] = nil
            view.leave { [weak self] node, time in self?.leave(node, in: time) { $0.opacity = 1 - $1 } }
        }
    }

    // MARK: What is the matter with somebody

    private func showConditions(_ fighters: [Fighter], _ deltaTime: CGFloat) {
        for (i, one) in fighters.enumerated() {
            let root = one.onScreen(one.root) + simd_float3(0, 0, one.depth)
            // The vault door comes up out of the floor.
            let isShut: Float = one.status.vault > 0 ? 1 : 0
            vaultShare[i] += (isShut - vaultShare[i]) * Float(1 - exp(-deltaTime / 0.05))
            if vaultShare[i] > 0.01 {
                let door = vaults[i] ?? { let door = vaultDoor(); scene.rootNode.addChildNode(door); vaults[i] = door; return door }()
                door.position = at(simd_float3(root.x + one.facing * 48, -180 * (1 - vaultShare[i]), root.z + 4))
                door.eulerAngles.y = CGFloat(one.facing) * 0.95
                door.isHidden = false
            } else { vaults[i]?.isHidden = true }

            if one.status.frozen > 0 {
                let ball = balls[i] ?? { let ball = beachBall(); scene.rootNode.addChildNode(ball); balls[i] = ball; return ball }()
                let head = one.onScreen(one.outside(one.body.place(one.kit.rig.crown))) + simd_float3(0, 0, one.depth)
                ball.isHidden = false
                ball.position = at(head + simd_float3(0, 24, 8))
                ball.eulerAngles.z = -clock * 7
            } else { balls[i]?.isHidden = true }

            if one.status.loaded > 0 {
                if loads[i] == nil, let back = figures[i].node(of: .spine2) { let load = tabStack(); back.addChildNode(load); loads[i] = load }
            } else if let load = loads[i] {
                loads[i] = nil
                // They slide off and fall.
                let place = load.worldPosition
                load.removeFromParentNode()
                for card in load.childNodes {
                    card.removeFromParentNode()
                    let holder = SCNNode(), drift = CGFloat.random(in: -90...90), turn = CGFloat.random(in: -5...5), from = SCNVector3(place.x, place.y + card.position.y * CGFloat(scale), place.z)
                    card.scale = SCNVector3(CGFloat(scale), CGFloat(scale), CGFloat(scale))
                    card.position = SCNVector3Zero
                    card.eulerAngles = SCNVector3Zero
                    holder.addChildNode(card)
                    holder.position = from
                    scene.rootNode.addChildNode(holder)
                    leave(holder, in: 1.1) { node, t in
                        let time = t * 1.1
                        node.position = SCNVector3(from.x + drift * time, max(from.y - 490 * 1.6 * time * time, 4), from.z)
                        node.eulerAngles.z = node.position.y > 5 ? turn * time : node.eulerAngles.z * 0.9
                        node.opacity = min((1 - t) / 0.3, 1)
                    }
                }
            }
        }
        // Notes that stick to the shins of whoever is held by them.
        let held = fighters.firstIndex { $0.status.isStuck }
        if let held, shinNotes.isEmpty {
            for (n, bone) in [Bone.leftLeg, .leftFoot, .rightLeg, .rightFoot, .leftLeg, .rightLeg].enumerated() {
                guard let node = figures[held].node(of: bone) else { continue }
                let paper = SCNPlane(width: 13, height: 13)
                paper.materials = [ArenaArtwork.material(ArenaArtwork.note(n), roughness: 0.9)]
                let note = SCNNode(geometry: paper)
                // Seen from whichever side the viewer is on.
                let side: CGFloat = held == 0 ? -1 : 1
                note.position = SCNVector3(side * 8, n < 4 ? 6 + CGFloat(n) * 5 : 30, CGFloat.random(in: -2...4))
                note.eulerAngles = SCNVector3(.random(in: -0.3...0.3), side * .pi / 2 + .random(in: -0.3...0.3), .random(in: -0.6...0.6))
                node.addChildNode(note)
                shinNotes.append(note)
            }
        } else if held == nil, !shinNotes.isEmpty {
            for note in shinNotes { note.removeFromParentNode() }
            shinNotes = []
        }
    }

    private func vaultDoor() -> SCNNode {
        let node = SCNNode(), steel = ArenaArtwork.material(nil, color: NSColor(white: 0.5, alpha: 1), roughness: 0.36, metalness: 0.85), bright = ArenaArtwork.material(nil, color: NSColor(white: 0.78, alpha: 1), roughness: 0.25, metalness: 0.95)
        func add(_ geometry: SCNGeometry, _ material: SCNMaterial, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, turn: SCNVector3 = SCNVector3Zero) {
            geometry.materials = [material]
            let part = SCNNode(geometry: geometry)
            part.position = SCNVector3(length(x), length(y), length(z))
            part.eulerAngles = turn
            node.addChildNode(part)
        }
        add(SCNBox(width: length(96), height: length(176), length: length(13), chamferRadius: length(2.5)), steel, 0, 88, 0)
        add(SCNBox(width: length(80), height: length(160), length: length(3), chamferRadius: length(1.5)), bright, 0, 88, 7)
        add(SCNTorus(ringRadius: length(17), pipeRadius: length(1.7)), steel, 0, 96, 14, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        for n in 0..<3 { add(SCNCapsule(capRadius: length(1.3), height: length(34)), steel, 0, 96, 14, turn: SCNVector3(0, 0, CGFloat(n) * .pi / 3)) }
        add(SCNCylinder(radius: length(5), height: length(8)), bright, 0, 96, 12, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        for x in [-41.0, 41] { for y in [16.0, 64, 112, 160] { add(SCNCylinder(radius: length(2.3), height: length(3)), steel, x, y, 8, turn: SCNVector3(CGFloat.pi / 2, 0, 0)) } }
        return node
    }

    private func beachBall() -> SCNNode {
        let ball = SCNSphere(radius: length(12))
        ball.segmentCount = 48
        let disc = SCNPlane(width: length(24), height: length(24)), face = looks.get("ball") { ArenaArtwork.material(ArenaArtwork.beachBall(), roughness: 0.3) }
        face.blendMode = .alpha
        disc.cornerRadius = length(12)
        disc.materials = [face]
        return SCNNode(geometry: disc)
    }

    /// In centimetres, because it hangs on the body.
    private func tabStack() -> SCNNode {
        let node = SCNNode()
        for n in 0..<7 {
            let card = SCNBox(width: 46, height: 10, length: 1.2, chamferRadius: 0.4), face = looks.get("tab \(n)") { ArenaArtwork.material(ArenaArtwork.tab(n), roughness: 0.6) }, edge = looks.plain(0.8)
            card.materials = [face, edge, face, edge, edge, edge]
            let part = SCNNode(geometry: card)
            part.position = SCNVector3(CGFloat.random(in: -3...3), -22 + CGFloat(n) * 10.4, -33 + CGFloat.random(in: -3...3))
            part.eulerAngles = SCNVector3(0, CGFloat.pi / 2 + .random(in: -0.16...0.16), CGFloat.random(in: -0.07...0.07))
            node.addChildNode(part)
        }
        return node
    }
}

/// Materials that have been made once.
private final class Looks {
    private var all: [String: SCNMaterial] = [:]

    func find(_ name: String, _ make: () -> SCNMaterial?) -> SCNMaterial? {
        if let known = all[name] { return known }
        let new = make()
        all[name] = new
        return new
    }

    func get(_ name: String, _ make: () -> SCNMaterial) -> SCNMaterial { find(name, make) ?? SCNMaterial() }

    /// One shade of grey.
    func plain(_ white: Double, roughness: Double = 0.8) -> SCNMaterial { get("plain \(white) \(roughness)") { ArenaArtwork.material(nil, color: NSColor(white: white, alpha: 1), roughness: roughness) } }
}

/// The things that make up a part of the floor: envelopes, notes, or a bin with paper flying into it.
private final class ZoneView {
    private struct Piece {
        let node: SCNNode
        var place: SCNVector3
        var speed: SCNVector3
        var spin: SCNVector3
        var start: CGFloat
        let rest: CGFloat
        var isDown = false
    }

    private let zone: Arena.Zone
    private let scale: CGFloat
    private var pieces: [Piece] = []
    private let holder = SCNNode()

    /// One of everything a zone is made of.
    static func shapes(_ kind: Arena.Zone.Kind, scale: CGFloat, looks: Looks) -> [SCNGeometry] {
        switch kind {
        case .mail:
            let card = SCNBox(width: 21 * scale, height: 14 * scale, length: 0.6 * scale, chamferRadius: 0), face = looks.get("envelope") { ArenaArtwork.material(ArenaArtwork.envelope(), roughness: 0.85) }, edge = looks.plain(0.88)
            card.materials = [face, edge, face, edge, edge, edge]
            return [card]
        case .notes:
            return (0..<15).map { n in
                let paper = SCNPlane(width: 15 * scale, height: 15 * scale)
                paper.materials = [looks.get("note \(n)") { ArenaArtwork.material(ArenaArtwork.note(n), roughness: 0.9) }]
                return paper
            }
        case .trash:
            let bin = SCNCone(topRadius: 17 * scale, bottomRadius: 12.5 * scale, height: 42 * scale)
            let wire = looks.get("bin") {
                let wire = KickArtwork.material(Glass.texture(KickArtwork.standardColors(ArenaArtwork.mesh())) ?? NSColor.gray)
                wire.diffuse.wrapS = .repeat
                wire.readsFromDepthBuffer = true
                wire.diffuse.contentsTransform = SCNMatrix4MakeScale(3, 1, 1)
                return wire
            }
            let clear = looks.get("nothing") {
                let clear = SCNMaterial()
                clear.transparency = 0
                clear.writesToDepthBuffer = false
                return clear
            }
            bin.radialSegmentCount = 48
            bin.materials = [wire, clear, clear]
            return [bin] + (0..<20).map { n in
                let ball = SCNSphere(radius: .random(in: 3.4...5) * scale)
                ball.segmentCount = 7
                ball.materials = [looks.plain(0.84 + 0.02 * Double(n % 7), roughness: 0.95)]
                return ball
            }
        }
    }

    init(_ zone: Arena.Zone, scene: SCNScene, scale: CGFloat, looks: Looks) {
        self.zone = zone
        self.scale = scale
        scene.rootNode.addChildNode(holder)
        let middle = CGFloat(zone.x) * scale, half = CGFloat(zone.half) * scale, shapes = Self.shapes(zone.kind, scale: scale, looks: looks)
        switch zone.kind {
        case .mail:
            for n in 0..<64 {
                let off = (CGFloat.random(in: -1...1) + .random(in: -1...1)) / 2
                add(shapes[0], SCNVector3(middle + off * half * 1.25, 350 * scale, CGFloat.random(in: -34...34) * scale), start: 0.1 + CGFloat(n) / 64 * 1.5,
                    rest: (2 + CGFloat.random(in: 0...15) * (1 - abs(off))) * scale)
            }
        case .notes:
            for paper in shapes {
                add(paper, SCNVector3(middle + CGFloat.random(in: -1...1) * half, (40 + CGFloat.random(in: 0...60)) * scale, CGFloat.random(in: -40...40) * scale), start: CGFloat.random(in: 0...0.12), rest: 2.5 * scale)
            }
        case .trash:
            let node = SCNNode(geometry: shapes[0])
            node.position = SCNVector3(middle, 21 * scale, 0)
            node.renderingOrder = 5
            holder.addChildNode(node)
            for (n, ball) in shapes.dropFirst().enumerated() { add(ball, SCNVector3(middle, 0, 0), start: CGFloat(n) * 0.08, rest: 0) }
        }
    }

    private func add(_ geometry: SCNGeometry, _ place: SCNVector3, start: CGFloat, rest: CGFloat) {
        let node = SCNNode(geometry: geometry)
        node.position = place
        node.isHidden = true
        node.eulerAngles = SCNVector3(CGFloat.random(in: -3...3), CGFloat.random(in: -3...3), CGFloat.random(in: -3...3))
        holder.addChildNode(node)
        pieces.append(Piece(
            node: node, place: place, speed: SCNVector3(CGFloat.random(in: -30...30) * scale, -60 * scale, 0), spin: SCNVector3(CGFloat.random(in: -7...7), CGFloat.random(in: -5...5), CGFloat.random(in: -5...5)), start: start, rest: rest
        ))
    }

    func advance(_ dt: CGFloat, time: CGFloat) {
        for n in pieces.indices where time >= pieces[n].start {
            pieces[n].node.isHidden = false
            if zone.kind == .trash {
                // Round and round, and down into the bin.
                let t = ((time - pieces[n].start) / 0.85), turn = CGFloat(n) * 2.4 + t * 9, far = max(1 - t, 0) * 92 * scale
                pieces[n].node.isHidden = t > 1
                pieces[n].node.position = SCNVector3(CGFloat(zone.x) * scale + cos(turn) * far, (44 + 70 * max(1 - t, 0) * (0.4 + 0.6 * sin(CGFloat(n)) * sin(CGFloat(n)))) * scale - max(t - 0.85, 0) * 160 * scale, sin(turn) * far * 0.5)
                continue
            }
            guard !pieces[n].isDown else { continue }
            var piece = pieces[n]
            // Paper hardly falls any faster after the first moment, and it sways.
            let most = (zone.kind == .mail ? 430 : 190) * scale
            piece.speed.y = max(piece.speed.y - 981 * scale * dt, -most)
            piece.place.x += (piece.speed.x + sin(time * 7 + CGFloat(n)) * 26 * scale) * dt
            piece.place.y += piece.speed.y * dt
            piece.node.eulerAngles.x += piece.spin.x * dt
            piece.node.eulerAngles.y += piece.spin.y * dt
            piece.node.eulerAngles.z += piece.spin.z * dt
            if piece.place.y <= piece.rest {
                piece.place.y = piece.rest
                piece.isDown = true
                // Lies flat, seen a little from above.
                piece.node.eulerAngles = SCNVector3(-CGFloat.pi / 2 + .random(in: 0.3...0.75), 0, CGFloat.random(in: -0.9...0.9))
            }
            piece.node.position = piece.place
            pieces[n] = piece
        }
    }

    func leave(_ away: (SCNNode, CGFloat) -> Void) { away(holder, 0.7) }
}
