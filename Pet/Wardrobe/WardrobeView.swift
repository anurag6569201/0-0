import SwiftUI

/// The window with all the outfits, and a page to put one together.
struct WardrobeView: View {
    @ObservedObject private var wardrobe = Wardrobe.shared
    private let columns = [GridItem(.adaptive(minimum: 124), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if Figure.all.contains(where: { $0 != .jackie && $0.isInstalled }) { characters }
                Text("Outfits").font(.headline)
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(wardrobe.figure.outfits + [wardrobe.custom]) { outfit in card(outfit) }
                }
                if !wardrobe.figure.hasOwnBody { accessories }
                if wardrobe.current.id == Wardrobe.customID { editor }
            }
            .padding(18)
        }
        .frame(minWidth: 440, minHeight: 420)
    }

    private var characters: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Character").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 10)], spacing: 10) {
                ForEach(Figure.all.filter(\.isInstalled)) { figure in
                    let isOn = wardrobe.figure == figure
                    Button { wardrobe.choose(figure) } label: {
                        VStack(spacing: 6) {
                            if let picture = Self.picture("face-\(figure.id)") {
                                Image(nsImage: picture).resizable().scaledToFit().frame(height: 76).clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                Image(systemName: "figure.stand").font(.system(size: 34)).frame(height: 76)
                            }
                            Text(figure.name).font(.callout)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(isOn ? 0.1 : 0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isOn ? Color.accentColor : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
    }

    private func card(_ outfit: Outfit) -> some View {
        let isWorn = wardrobe.current.id == outfit.id
        return Button { wardrobe.wear(outfit) } label: {
            VStack(spacing: 8) {
                Group {
                    if let picture = Self.picture(wardrobe.figure == .jackie ? outfit.id : "\(wardrobe.figure.id)-\(outfit.id)") {
                        Image(nsImage: picture).resizable().scaledToFit()
                    } else {
                        colors(of: outfit)
                    }
                }
                .frame(height: 150)
                Text(outfit.name).font(.callout)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(isWorn ? 0.1 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isWorn ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isWorn ? .isSelected : [])
    }

    /// The pet in each outfit and with each accessory. The pictures show the character, so they are not in the repository either.
    private static func picture(_ name: String) -> NSImage? {
        if let known = pictures[name] { return known }
        // Characters dressed up on Jackie's body have pictures of their own.
        let folders = Wardrobe.shared.figure.hasOwnBody ? ["wardrobe"] : ["wardrobe/costume", "wardrobe"]
        let picture = folders.lazy.compactMap { Figure.jackie.file("\($0)/\(name).png").flatMap(NSImage.init(contentsOf:)) }.first
        pictures[name] = picture
        return picture
    }
    private static var pictures: [String: NSImage] = [:]

    private func colors(of outfit: Outfit) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(Self.preview.filter { wardrobe.figure == .jackie || outfit.cloths[$0.garment] != nil }.enumerated()), id: \.offset) { _, part in
                Rectangle().fill(Color(hex: outfit.cloths[part.garment]?.color ?? part.original)).frame(height: part.height)
            }
        }
        .frame(width: 46)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.12)))
    }

    /// From head to toe, with the original colours.
    private static let preview: [(garment: Garment, original: UInt32, height: CGFloat)] = [
        (.hat, 0x97325E, 11), (.top, 0xE5E5E5, 13), (.sleeves, 0xE48F8D, 9), (.trousers, 0x8176C1, 26), (.socks, 0xA54F7A, 8), (.shoes, 0xE1CF93, 8)
    ]

    private var accessories: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Accessories").font(.headline)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Accessory.allCases) { accessory in
                    let isWorn = wardrobe.accessories.contains(accessory)
                    VStack(spacing: 8) {
                        Button { wardrobe.setWorn(!isWorn, accessory) } label: {
                            VStack(spacing: 7) {
                                Group {
                                    if let picture = Self.picture(accessory.id) {
                                        Image(nsImage: picture).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                                    } else {
                                        Image(systemName: accessory.symbol).font(.system(size: 26))
                                    }
                                }
                                .frame(height: 96)
                                Text(accessory.name).font(.callout)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isWorn ? .isSelected : [])
                        ColorPicker("\(accessory.name) colour", selection: Binding(
                            get: { Color(hex: wardrobe.color(of: accessory)) }, set: { wardrobe.setColor($0.hex, of: accessory) }
                        ), supportsOpacity: false).labelsHidden()
                    }
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(isWorn ? 0.1 : 0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isWorn ? Color.accentColor : .clear, lineWidth: 2))
                }
            }
        }
    }

    // MARK: My Outfit

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Make it yours").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                row(headwearLabel, [.hat, .hatBadge])
                row("Top", [.top, .badge], patterns: [.plain, .bands])
                row("Sleeves", [.sleeves, .patch], patterns: [.plain, .sideStripe, .bands, .plaid, .denim])
                row("Trousers", [.trousers, .cuffs], patterns: [.plain, .sideStripe, .plaid, .camouflage, .denim])
                row("Belt", [.belt])
                row("Edges", [.trim, .choker])
                row("Socks", [.socks], patterns: [.plain, .bands])
                row("Shoes", [.shoes])
                row("Hair", [.hair])
            }
            if !wardrobe.figure.hasOwnBody { HStack(spacing: 16) {
                Toggle("Goggles", isOn: wears([.goggles, .lenses], color: 0xBFBFBF))
                Toggle("Pouch", isOn: wears([.pouch], color: 0xBA9C68))
                Toggle("Long top", isOn: covers([.waist, .shoulders], like: .top))
                Toggle("Leggings", isOn: covers([.shins], like: .socks))
            } }
        }
    }

    private var headwearLabel: String {
        switch wardrobe.figure.id {
        case "michelle" where wardrobe.figure.hasOwnBody: "Headphones"
        case "ninja": "Mask & Cowl"
        case "kachujin": "Crown"
        case "michelle", "aj", "copzombie": "Cap"
        default: "Hat"
        }
    }

    @ViewBuilder
    private func row(_ name: String, _ garments: [Garment], patterns: [Cloth.Pattern] = []) -> some View {
        let first = garments[0], cloth = wardrobe.custom.cloths[first]
        if wardrobe.figure.garments.contains(first) { GridRow {
            Text(name)
            ColorPicker("\(name) colour", selection: color(garments, \.color), supportsOpacity: false).labelsHidden()
            if patterns.isEmpty {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            } else {
                Picker("\(name) pattern", selection: pattern(garments)) {
                    ForEach(patterns, id: \.self) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .frame(width: 130)
            }
            if let cloth, cloth.pattern != .plain {
                ColorPicker("\(name) second colour", selection: color(garments, \.second), supportsOpacity: false).labelsHidden()
            }
        } }
    }

    private func change(_ garments: [Garment], _ edit: (inout Cloth) -> Void) {
        var outfit = wardrobe.custom
        for garment in garments {
            var cloth = outfit.cloths[garment] ?? .plain(Self.preview.first { $0.garment == garments[0] }?.original ?? 0x888888)
            edit(&cloth)
            outfit.cloths[garment] = cloth
        }
        if wardrobe.figure.hasOwnBody { wardrobe.custom = outfit; return }
        // What only covers the skin goes along with the garment it belongs to.
        for (cover, garment) in [(Garment.waist, Garment.top), (.shoulders, .top), (.shins, .socks)]
        where outfit.cloths[cover] != nil && garments.contains(garment) { outfit.cloths[cover] = outfit.cloths[garment] }
        wardrobe.custom = outfit
    }

    private func color(_ garments: [Garment], _ part: WritableKeyPath<Cloth, UInt32>) -> Binding<Color> {
        Binding(
            get: { Color(hex: wardrobe.custom.cloths[garments[0]]?[keyPath: part] ?? Self.preview.first { $0.garment == garments[0] }?.original ?? 0x898AC4) },
            set: { color in change(garments) { $0[keyPath: part] = color.hex } }
        )
    }

    private func pattern(_ garments: [Garment]) -> Binding<Cloth.Pattern> {
        Binding(
            get: { wardrobe.custom.cloths[garments[0]]?.pattern ?? .plain },
            set: { pattern in
                change(garments) { cloth in
                    // Something to see straight away: a second colour that differs from the first.
                    if cloth.pattern == .plain { cloth.second = cloth.isDark ? 0xF1EEE7 : 0x23252A }
                    cloth.pattern = pattern
                    cloth.third = pattern == .camouflage ? cloth.mixed : 0xE9D9B8
                    cloth.size = pattern.usualSize
                }
            }
        )
    }

    private func wears(_ garments: [Garment], color: UInt32) -> Binding<Bool> {
        Binding(
            get: { wardrobe.custom.cloths[garments[0]]?.isHidden != true },
            set: { isWorn in
                var outfit = wardrobe.custom
                for garment in garments { outfit.cloths[garment] = isWorn ? nil : Cloth.none }
                wardrobe.custom = outfit
            }
        )
    }

    private func covers(_ garments: [Garment], like other: Garment) -> Binding<Bool> {
        Binding(
            get: { wardrobe.custom.cloths[garments[0]] != nil },
            set: { isCovered in
                var outfit = wardrobe.custom
                for garment in garments { outfit.cloths[garment] = isCovered ? outfit.cloths[other] : nil }
                wardrobe.custom = outfit
            }
        )
    }
}

private extension Cloth.Pattern {
    var name: String {
        switch self {
        case .plain: "Plain"
        case .bands: "Stripes"
        case .sideStripe: "Side Stripe"
        case .plaid: "Plaid"
        case .camouflage: "Camouflage"
        case .denim: "Denim"
        }
    }

    var usualSize: Float {
        switch self {
        case .sideStripe: 1.7
        case .plaid: 7
        case .camouflage: 9
        default: 3.4
        }
    }
}

private extension Cloth {
    var isDark: Bool { (color >> 16 & 255) * 3 + (color >> 8 & 255) * 6 + (color & 255) < 1300 }
    /// Halfway between the two colours.
    var mixed: UInt32 { ((color & 0xFEFEFE) >> 1) + ((second & 0xFEFEFE) >> 1) }
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    var hex: UInt32 {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return 0 }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return byte(color.redComponent) << 16 | byte(color.greenComponent) << 8 | byte(color.blueComponent)
    }
}

/// Opens the wardrobe in a window of its own. The app has no other windows people can click.
enum WardrobeWindow {
    private static var window: NSWindow?

    static func show() {
        let window = window ?? {
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 580, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
            )
            window.title = "Wardrobe"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: WardrobeView())
            window.center()
            return window
        }()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
