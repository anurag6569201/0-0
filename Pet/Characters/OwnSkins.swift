/// The outfits of the characters that have a body and textures of their own.
nonisolated extension Figure {
    var ownOutfits: [Outfit] {
        switch id {
        case "michelle": Self.michelleOwn
        case "aj": Self.ajOwn
        case "copzombie": Self.copzombieOwn
        case "ninja": Self.ninjaOwn
        case "kachujin": Self.kachujinOwn
        default: Outfit.all
        }
    }

    /// What can be given a colour of its own in the wardrobe.
    var ownGarments: Set<Garment> {
        switch id {
        case "michelle": [.hat, .top, .trousers, .belt, .trim, .shoes, .hair]
        case "aj": [.hat, .top, .sleeves, .trousers, .shoes, .pouch]
        case "copzombie": [.hat, .top, .trousers, .shoes]
        case "ninja": [.hat, .top, .sleeves, .trousers, .belt, .socks, .shoes]
        case "kachujin": [.top, .sleeves, .belt, .trim, .hair]
        default: Set(Garment.allCases)
        }
    }

    /// How far from the middle the arms begin, in centimetres, with the arms out to the sides.
    var ownShoulder: Float {
        switch id {
        case "aj": 16
        case "ninja", "copzombie": 21
        case "kachujin": 19
        default: 16
        }
    }

    private static let michelleOwn = [
        Outfit.original,
        Outfit(id: "neon", name: "Neon Night", [
            ([.trousers], .plain(0x232329)), ([.patch, .laces, .pins], .plain(0xC6F24E)), ([.top], .plain(0x232329)), ([.trim, .belt, .cuffs], .plain(0xC6F24E)),
            ([.hat], .plain(0x2C2C33)), ([.hatBadge], .plain(0xC6F24E)), ([.lenses], .plain(0xB6E33C)),
            ([.shoes], .plain(0x232329)), ([.toes], .plain(0xC6F24E)), ([.soles], .plain(0xD8D8D4))
        ]),
        Outfit(id: "court", name: "Court", [
            ([.trousers], Cloth(color: 0x1F3A6E, pattern: .sideStripe, second: 0xD8D6CF, size: 2.4)), ([.patch], .plain(0xD8D6CF)), ([.belt, .cuffs, .trim], .plain(0x16294E)),
            ([.top], .plain(0xD8D6CF)), ([.hat], .plain(0xD8D6CF)), ([.hatBadge], .plain(0xC23B2C)), ([.lenses], .plain(0x3E6FB8)), ([.pins, .laces, .toes], .plain(0xC23B2C)),
            ([.shoes], .plain(0xD8D6CF))
        ]),
        Outfit(id: "sunset", name: "Sunset", [
            ([.trousers], .plain(0xD2603A)), ([.patch, .hatBadge], .plain(0xE8B04B)), ([.belt, .cuffs, .trim], .plain(0x4A2340)), ([.top], .plain(0x6E3357)),
            ([.hat], .plain(0x6E3357)), ([.lenses], .plain(0xE8A03C)), ([.pins, .laces, .toes], .plain(0xE8B04B)), ([.shoes], .plain(0x4A2340))
        ]),
        Outfit(id: "jungle", name: "Jungle", [
            ([.trousers], Cloth(color: 0x6B6F4B, pattern: .camouflage, second: 0x3F4630, third: 0xA49A73, size: 10)), ([.patch], .plain(0x2A2D24)), ([.belt, .cuffs, .trim], .plain(0x2A2D24)),
            ([.top], .plain(0x33372B)), ([.hat], .plain(0x3D422F)), ([.hatBadge, .pins, .laces], .plain(0xC9B458)), ([.lenses], .plain(0xC9B458)), ([.toes], .plain(0x6B6F4B))
        ])
    ]

    private static let ajOwn = [
        Outfit.original,
        Outfit(id: "blue", name: "Blue Note", [
            ([.hat], .plain(0x2F5AA8)), ([.top, .sleeves], .plain(0x2A3347)), ([.waist], .plain(0xD8D6CF)), ([.trousers], .plain(0x6B7A94)), ([.pouch], .plain(0xB5602F)), ([.shoes], .plain(0xC9C6BE))
        ]),
        Outfit(id: "mint", name: "Mint", [
            ([.hat], .plain(0x2A2D33)), ([.top, .sleeves], .plain(0x6FA892)), ([.waist], .plain(0xD8D6CF)), ([.trousers], .plain(0x3A3D45)), ([.pouch], .plain(0x2A2D33)), ([.shoes], .plain(0xC9C6BE))
        ]),
        Outfit(id: "varsity", name: "Varsity", [
            ([.hat], .plain(0xC79A2F)), ([.top], .plain(0x7E1F2B)), ([.sleeves], .plain(0xCFC9BA)), ([.waist], .plain(0xCFC9BA)), ([.trousers], .plain(0x34456B)), ([.pouch], .plain(0x34456B)), ([.shoes], .plain(0xCFC9BA))
        ]),
        Outfit(id: "midnight", name: "Midnight", [
            ([.hat], .plain(0x6B5CA5)), ([.top, .sleeves], .plain(0x2A2C32)), ([.waist], .plain(0x6B5CA5)), ([.trousers], .plain(0x24262B)), ([.pouch], .plain(0x4B3F7D)), ([.shoes], .plain(0x8F8AA8))
        ])
    ]

    private static let copzombieOwn = [
        Outfit.original,
        Outfit(id: "patrol", name: "Patrol", [
            ([.top], .plain(0x22365C)), ([.hat], .plain(0x22365C)), ([.patch], .plain(0x2E4776)), ([.trousers], .plain(0x2A3040)), ([.shoes], .plain(0x201F20))
        ]),
        Outfit(id: "desert", name: "Desert", [
            ([.top], .plain(0x9A8258)), ([.hat], .plain(0x7D6843)), ([.patch], .plain(0x7D6843)), ([.trousers], .plain(0x6F6247)), ([.shoes], .plain(0x54442F))
        ]),
        Outfit(id: "rescue", name: "Rescue", [
            ([.top], .plain(0xB9A021)), ([.hat], .plain(0x2A2D33)), ([.patch], .plain(0xB9A021)), ([.trousers], .plain(0x2A2D33)), ([.shoes], .plain(0x201F20))
        ]),
        Outfit(id: "blood", name: "Blood Red", [
            ([.top], .plain(0x6E1A1F)), ([.hat], .plain(0x6E1A1F)), ([.patch], .plain(0x3A1214)), ([.trousers], .plain(0x232122)), ([.shoes], .plain(0x201F20))
        ])
    ]

    private static let ninjaOwn = [
        Outfit.original,
        Outfit(id: "shadow", name: "Shadow", [
            ([.top, .waist, .trousers, .hat, .choker], .plain(0x25272C)), ([.belt, .pouch, .sleeves, .socks, .shoes], .plain(0x8E1722))
        ]),
        Outfit(id: "snow", name: "Snow", [
            ([.top, .waist, .trousers, .hat, .choker], .plain(0xD0D3D6)), ([.belt, .pouch, .sleeves, .socks, .shoes], .plain(0x49535F))
        ]),
        Outfit(id: "ember", name: "Ember", [
            ([.top, .waist, .trousers, .hat, .choker], .plain(0xA3341F)), ([.belt, .pouch, .sleeves, .socks, .shoes], .plain(0x2A2322))
        ]),
        Outfit(id: "forest", name: "Forest", [
            ([.top, .waist, .hat, .choker], .plain(0x3F4F38)), ([.trousers], Cloth(color: 0x5B6A48, pattern: .camouflage, second: 0x34412E, third: 0x8E8A66, size: 10)),
            ([.belt, .pouch, .sleeves, .socks, .shoes], .plain(0x5B4632))
        ])
    ]

    private static let kachujinOwn = [
        Outfit.original,
        Outfit(id: "indigo", name: "Indigo", [
            ([.top, .sleeves], .plain(0x2B4478)), ([.trim, .belt], .plain(0x15161A)), ([.patch], .plain(0x1C2C50)), ([.choker], .plain(0xB9B2A2)), ([.pins], .plain(0x3E6FB8)), ([.hatBadge], .plain(0xB9BCC2))
        ]),
        Outfit(id: "jade", name: "Jade", [
            ([.top, .sleeves], .plain(0x2F6B52)), ([.trim, .belt], .plain(0x18211D)), ([.patch], .plain(0x1F4537)), ([.choker], .plain(0xC79A2F)), ([.pins], .plain(0xC79A2F))
        ]),
        Outfit(id: "ivory", name: "Ivory", [
            ([.top, .sleeves], .plain(0xD0CABB)), ([.trim, .belt], .plain(0x8E1722)), ([.patch], .plain(0x8E1722)), ([.choker], .plain(0x8E1722)), ([.pins], .plain(0x8E1722))
        ]),
        Outfit(id: "midnight", name: "Midnight", [
            ([.top, .sleeves], .plain(0x2A2C32)), ([.trim], .plain(0x6B5CA5)), ([.belt], .plain(0x17181B)), ([.patch], .plain(0x4B3F7D)), ([.choker], .plain(0x6B5CA5)), ([.pins], .plain(0x6B5CA5)), ([.waist], .plain(0x4A4C54))
        ])
    ]
}
