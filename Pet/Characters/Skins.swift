/// The signature outfits and garment palettes for every character on Jackie's shared rig.
nonisolated extension Figure {
    var outfits: [Outfit] {
        if hasOwnBody { return ownOutfits }
        return switch id {
        case "michelle": Self.michelleOutfits
        case "aj": Self.ajOutfits
        case "copzombie": Self.copzombieOutfits
        case "ninja": Self.ninjaOutfits
        case "kachujin": Self.kachujinOutfits
        default: Outfit.all
        }
    }

    /// Every character on Jackie's body uses her full 25-region garment map, so all parts can be customised.
    var garments: Set<Garment> {
        hasOwnBody ? ownGarments : Set(Garment.allCases)
    }

    /// Shared Jackie shoulder coordinate (cm) for arm/torso pattern alignment.
    var shoulder: Float { hasOwnBody ? ownShoulder : 16 }

    /// Builds an outfit by layering specific garment overrides onto a character's signature base look.
    private static func outfit(
        id: String,
        name: String,
        base: [(garments: [Garment], cloth: Cloth)],
        _ overrides: [(garments: [Garment], cloth: Cloth)]
    ) -> Outfit {
        Outfit(id: id, name: name, base + overrides)
    }

    // MARK: - Michelle (Street-Pop DJ / Skater: forward snapback cap, sport visor shades, twin buns)

    private static let michelleBase: [(garments: [Garment], cloth: Cloth)] = [
        ([.goggles, .lenses, .pins], .none),
        ([.hair], .plain(0x3A2520)),
        ([.choker], .plain(0x1E2026)),
        ([.socks], .plain(0xECEAE4)),
        ([.soles], .plain(0xEAE8E2))
    ]

    private static let michelleOutfits = [
        outfit(id: "original", name: "Original", base: michelleBase, [
            ([.hat, .hatBadge], .plain(0xD84B57)),
            ([.top, .badge], .plain(0xF3F0E8)), ([.sleeves, .patch], .plain(0x278783)),
            ([.trim, .belt], .plain(0x1F3541)),
            ([.trousers], Cloth(color: 0x32507B, pattern: .denim, second: 0x6F92BE)), ([.cuffs], .plain(0x233A5B)),
            ([.pouch], .plain(0xD84B57)), ([.sockBand], .plain(0xF6D365)),
            ([.shoes], .plain(0xF3F0E8)), ([.toes, .laces], .plain(0xD84B57))
        ]),
        outfit(id: "neon", name: "Neon Night", base: michelleBase, [
            ([.hat, .hatBadge], .plain(0x23242B)),
            ([.top, .badge, .shoulders, .waist], .plain(0x202127)), ([.sleeves, .patch], .plain(0x2B2D36)),
            ([.trim, .belt, .cuffs, .choker], .plain(0xC6F24E)),
            ([.trousers], Cloth(color: 0x1D1E24, pattern: .sideStripe, second: 0xC6F24E, size: 1.8)),
            ([.pouch], .plain(0x2C2E36)), ([.socks], .plain(0x202127)), ([.sockBand], .plain(0xC6F24E)),
            ([.shoes], .plain(0x23242B)), ([.toes, .laces], .plain(0xC6F24E)), ([.soles], .plain(0xD8D8D4))
        ]),
        outfit(id: "court", name: "Court", base: michelleBase, [
            ([.hat, .hatBadge], .plain(0xECEAE3)),
            ([.top, .badge], .plain(0xECEAE3)), ([.sleeves, .patch], Cloth(color: 0x1F3A6E, pattern: .sideStripe, second: 0xECEAE3, size: 1.7)),
            ([.trim, .belt, .cuffs], .plain(0x16294E)),
            ([.trousers], Cloth(color: 0x1F3A6E, pattern: .sideStripe, second: 0xECEAE3, size: 2.0)),
            ([.pouch], .none), ([.sockBand], .plain(0xC8372D)),
            ([.shoes], .plain(0xECEAE3)), ([.toes, .laces], .plain(0xC8372D))
        ]),
        outfit(id: "sunset", name: "Sunset", base: michelleBase, [
            ([.hat, .hatBadge], .plain(0x6E3357)),
            ([.top, .badge], Cloth(color: 0xF5D6A8, pattern: .bands, second: 0xD2603A, size: 3.4)),
            ([.sleeves, .patch], .plain(0x6E3357)), ([.trim, .belt, .cuffs], .plain(0x4A2340)),
            ([.trousers], .plain(0xD2603A)), ([.pouch], .plain(0xF0B24A)),
            ([.sockBand], .plain(0xF0B24A)), ([.shoes], .plain(0x4A2340)), ([.toes, .laces], .plain(0xF0B24A))
        ]),
        outfit(id: "jungle", name: "Jungle", base: michelleBase, [
            ([.hat, .hatBadge], .plain(0x3D4330)),
            ([.top, .badge, .shoulders], .plain(0x303528)), ([.sleeves, .patch], .plain(0x464D38)),
            ([.trim, .belt, .cuffs], .plain(0x23271E)),
            ([.trousers], Cloth(color: 0x6B6F4B, pattern: .camouflage, second: 0x3F4630, third: 0xA49A73, size: 9.5)),
            ([.pouch], .plain(0x3D4330)), ([.socks], .plain(0x2A2E23)), ([.sockBand], .plain(0xD4BE5C)),
            ([.shoes], .plain(0x303528)), ([.toes], .plain(0x6B6F4B)), ([.laces], .plain(0xD4BE5C))
        ])
    ]

    // MARK: - Aj (Varsity Street Kid: backwards cap, puffy hoodie collar, cross-body sling, full hoodie & joggers)

    private static let ajBase: [(garments: [Garment], cloth: Cloth)] = [
        ([.goggles, .lenses, .pins, .pouch, .choker], .none),
        ([.hair], .plain(0x1E1A18)),
        ([.socks], .plain(0xE5E2DA)),
        ([.soles], .plain(0xECE9E2))
    ]

    private static let ajOutfits = [
        outfit(id: "original", name: "Original", base: ajBase, [
            ([.hat, .hatBadge], .plain(0xC6322C)),
            ([.top, .badge, .shoulders, .waist], .plain(0xC6322C)),
            ([.sleeves, .patch], Cloth(color: 0xC6322C, pattern: .sideStripe, second: 0xF2EDE2, size: 1.7)),
            ([.trim], .plain(0xF2EDE2)), ([.belt], .plain(0x2A3852)),
            ([.trousers, .cuffs, .shins], Cloth(color: 0x35537C, pattern: .denim, second: 0x7A9BC2)),
            ([.sockBand], .plain(0xF2EDE2)),
            ([.shoes], .plain(0xF0ECE4)), ([.toes], .plain(0xC6322C)), ([.laces], .plain(0x242830))
        ]),
        outfit(id: "blue", name: "Blue Note", base: ajBase, [
            ([.hat, .hatBadge], .plain(0x2F5AA8)),
            ([.top, .badge, .shoulders, .sleeves, .patch], .plain(0x283246)),
            ([.waist, .trim], .plain(0xDCD9D0)), ([.belt], .plain(0x232B3A)),
            ([.trousers, .cuffs, .shins], .plain(0x64748E)),
            ([.sockBand], .plain(0xE2E0D8)),
            ([.shoes], .plain(0xD8D5CD)), ([.toes], .plain(0x2F5AA8)), ([.laces], .plain(0x283246))
        ]),
        outfit(id: "mint", name: "Mint", base: ajBase, [
            ([.hat, .hatBadge], .plain(0x282C32)),
            ([.top, .badge, .shoulders, .sleeves, .patch], .plain(0x6CA892)),
            ([.waist, .trim], .plain(0xEAE7DF)), ([.belt], .plain(0x282C32)),
            ([.trousers, .cuffs, .shins], .plain(0x343840)),
            ([.sockBand], .plain(0x74B49B)),
            ([.shoes], .plain(0xDCD9D1)), ([.toes], .plain(0x6CA892)), ([.laces], .plain(0x282C32))
        ]),
        outfit(id: "varsity", name: "Varsity", base: ajBase, [
            ([.hat, .hatBadge], .plain(0xC99B2E)),
            ([.top, .badge, .shoulders], .plain(0x7E1F2B)),
            ([.sleeves, .patch, .waist, .trim], .plain(0xDFD9CA)),
            ([.trousers, .cuffs, .shins, .belt], .plain(0x2F4166)),
            ([.sockBand], .plain(0x7E1F2B)),
            ([.shoes], .plain(0xDFD9CA)), ([.toes], .plain(0x7E1F2B)), ([.laces], .plain(0xC99B2E))
        ]),
        outfit(id: "midnight", name: "Midnight", base: ajBase, [
            ([.hat, .hatBadge], .plain(0x6B5CA5)),
            ([.top, .badge, .shoulders, .sleeves, .patch], .plain(0x262830)),
            ([.waist, .trim], .plain(0x6B5CA5)), ([.belt], .plain(0x1B1C22)),
            ([.trousers, .cuffs, .shins], .plain(0x1F2127)),
            ([.socks], .plain(0x262830)), ([.sockBand], .plain(0xD8D4EA)),
            ([.shoes], .plain(0x8B86A6)), ([.toes, .laces], .plain(0x262830))
        ])
    ]

    // MARK: - Ninja (Shinobi Assassin: cowl, lower-face mask, steel forehead plate, headband tails & back katana)

    private static let ninjaBase: [(garments: [Garment], cloth: Cloth)] = [
        ([.goggles, .lenses, .pins, .pouch], .none),
        ([.soles], .plain(0x1B1C20))
    ]

    private static let ninjaOutfits = [
        outfit(id: "original", name: "Original", base: ninjaBase, [
            ([.hat, .hatBadge, .hair, .choker, .top, .badge, .shoulders, .waist, .trousers, .cuffs], .plain(0x282B3A)),
            ([.sleeves, .patch, .shins, .socks], .plain(0x1D1F2A)),
            ([.belt, .trim, .sockBand], .plain(0x3F465E)),
            ([.shoes, .toes], .plain(0x1C1E26)), ([.laces], .plain(0x4E5672))
        ]),
        outfit(id: "shadow", name: "Shadow", base: ninjaBase, [
            ([.hat, .hatBadge, .hair, .choker, .top, .badge, .shoulders, .waist, .trousers, .cuffs], .plain(0x1E2025)),
            ([.sleeves, .patch, .shins, .socks], .plain(0x16171B)),
            ([.belt, .trim, .sockBand, .laces], .plain(0x9E1B28)),
            ([.shoes, .toes], .plain(0x22171A))
        ]),
        outfit(id: "snow", name: "Snow", base: ninjaBase, [
            ([.hat, .hatBadge, .hair, .choker, .top, .badge, .shoulders, .waist, .trousers, .cuffs], .plain(0xDCE0E5)),
            ([.sleeves, .patch, .shins, .socks], .plain(0x525D6B)),
            ([.belt, .trim, .sockBand], .plain(0x3B4450)),
            ([.shoes, .toes], .plain(0x454F5C)), ([.laces], .plain(0xDCE0E5)), ([.soles], .plain(0x2D333B))
        ]),
        outfit(id: "ember", name: "Ember", base: ninjaBase, [
            ([.hat, .hatBadge, .hair, .choker, .top, .badge, .shoulders, .waist, .trousers, .cuffs], .plain(0x9E311E)),
            ([.sleeves, .patch, .shins, .socks], .plain(0x262020)),
            ([.belt, .trim, .sockBand], .plain(0xD98B2B)),
            ([.shoes, .toes], .plain(0x241E1E)), ([.laces], .plain(0xD98B2B))
        ]),
        outfit(id: "forest", name: "Forest", base: ninjaBase, [
            ([.hat, .hatBadge, .hair, .choker, .top, .badge, .shoulders, .waist], .plain(0x3B4B35)),
            ([.trousers, .cuffs], Cloth(color: 0x5B6A48, pattern: .camouflage, second: 0x34412E, third: 0x8E8A66, size: 9.5)),
            ([.sleeves, .patch, .shins, .socks], .plain(0x4A3A2A)),
            ([.belt, .trim, .sockBand], .plain(0x634D37)),
            ([.shoes, .toes], .plain(0x3A2E22)), ([.laces], .plain(0x8E8A66))
        ])
    ]

    // MARK: - Kachujin (Martial Mystic Warrior: high warrior topknot & gold crown, brow circlet, forearm bracers & waist sash)

    private static let kachujinBase: [(garments: [Garment], cloth: Cloth)] = [
        ([.goggles, .lenses, .pins, .pouch], .none),
        ([.soles], .plain(0x2B2724))
    ]

    private static let kachujinOutfits = [
        outfit(id: "original", name: "Original", base: kachujinBase, [
            ([.hat, .hatBadge, .hair], .plain(0x251C18)),
            ([.top, .badge, .shoulders], .plain(0x8C2228)),
            ([.waist], .plain(0xDFD8C8)),
            ([.sleeves, .patch], .plain(0x2B2523)),
            ([.trim, .belt, .choker], .plain(0xD4A838)),
            ([.trousers, .cuffs], .plain(0x2A282B)),
            ([.shins, .socks], .plain(0xDFD8C8)), ([.sockBand], .plain(0xD4A838)),
            ([.shoes, .toes], .plain(0x2B2523)), ([.laces], .plain(0xD4A838))
        ]),
        outfit(id: "indigo", name: "Indigo", base: kachujinBase, [
            ([.hat, .hatBadge, .hair], .plain(0x1B1D24)),
            ([.top, .badge, .shoulders], .plain(0x29447A)),
            ([.waist], .plain(0xD8DCE2)),
            ([.sleeves, .patch], .plain(0x1B2B4E)),
            ([.trim, .belt], .plain(0x16181E)), ([.choker], .plain(0xC2C7D0)),
            ([.trousers, .cuffs], .plain(0x1E2330)),
            ([.shins, .socks], .plain(0xCBD0D8)), ([.sockBand], .plain(0xC2C7D0)),
            ([.shoes, .toes], .plain(0x181B24)), ([.laces], .plain(0x4E7AC7))
        ]),
        outfit(id: "jade", name: "Jade", base: kachujinBase, [
            ([.hat, .hatBadge, .hair], .plain(0x1E1A17)),
            ([.top, .badge, .shoulders], .plain(0x2B6A50)),
            ([.waist], .plain(0xE3DEC9)),
            ([.sleeves, .patch], .plain(0x1D4736)),
            ([.trim, .belt, .choker], .plain(0xCFA032)),
            ([.trousers, .cuffs], .plain(0x212B27)),
            ([.shins, .socks], .plain(0xE3DEC9)), ([.sockBand], .plain(0xCFA032)),
            ([.shoes, .toes], .plain(0x1C2622)), ([.laces], .plain(0xCFA032))
        ]),
        outfit(id: "ivory", name: "Ivory", base: kachujinBase, [
            ([.hat, .hatBadge, .hair], .plain(0x2A221E)),
            ([.top, .badge, .shoulders, .sleeves, .patch], .plain(0xEAE4D7)),
            ([.waist], .plain(0xD2CBB9)),
            ([.trim, .belt, .choker], .plain(0x9A1B26)),
            ([.trousers, .cuffs], .plain(0x2D2A2C)),
            ([.shins, .socks], .plain(0xEAE4D7)), ([.sockBand], .plain(0x9A1B26)),
            ([.shoes, .toes], .plain(0x262224)), ([.laces], .plain(0x9A1B26))
        ]),
        outfit(id: "midnight", name: "Midnight", base: kachujinBase, [
            ([.hat, .hatBadge, .hair], .plain(0x1A1821)),
            ([.top, .badge, .shoulders], .plain(0x282A34)),
            ([.waist], .plain(0x464854)),
            ([.sleeves, .patch], .plain(0x1D1E26)),
            ([.trim, .choker], .plain(0x7B68EE)), ([.belt], .plain(0x15161C)),
            ([.trousers, .cuffs], .plain(0x1B1C24)),
            ([.shins, .socks], .plain(0x2E303C)), ([.sockBand], .plain(0x8874C9)),
            ([.shoes, .toes], .plain(0x17181E)), ([.laces], .plain(0x7B68EE))
        ])
    ]

    // MARK: - Cop Zombie (Stylized Undead Patrol Officer: peaked officer cap & gold shield, chest badge, epaulettes, duty belt)

    private static let copzombieBase: [(garments: [Garment], cloth: Cloth)] = [
        ([.goggles, .lenses, .pins, .choker], .none),
        ([.hair], .plain(0x2E3532)),
        ([.hatBadge], .plain(0xD8AE3A)),
        ([.belt], .plain(0x1A1B1E)),
        ([.pouch], .plain(0x1F2024)),
        ([.socks], .plain(0x1E2024)),
        ([.soles], .plain(0x171719))
    ]

    private static let copzombieOutfits = [
        outfit(id: "original", name: "Original", base: copzombieBase, [
            ([.hat], .plain(0x263A5E)),
            ([.top, .badge, .shoulders, .waist], .plain(0x3A557C)),
            ([.sleeves, .patch], .plain(0x2F4668)),
            ([.trim], .plain(0x1E2E4A)),
            ([.trousers, .cuffs, .shins], .plain(0x222B3C)),
            ([.sockBand], .plain(0x222B3C)),
            ([.shoes, .toes], .plain(0x1D1E21)), ([.laces], .plain(0x36383F))
        ]),
        outfit(id: "patrol", name: "Patrol", base: copzombieBase, [
            ([.hat], .plain(0x1D2D4C)),
            ([.top, .badge, .shoulders, .waist, .sleeves], .plain(0x203254)),
            ([.patch], .plain(0xD8AE3A)), ([.trim], .plain(0x142038)),
            ([.trousers, .cuffs, .shins], Cloth(color: 0x1A2232, pattern: .sideStripe, second: 0xD8AE3A, size: 1.4)),
            ([.sockBand], .plain(0x1A2232)),
            ([.shoes, .toes], .plain(0x18191C)), ([.laces], .plain(0x2E3138))
        ]),
        outfit(id: "desert", name: "Desert", base: copzombieBase, [
            ([.hat], .plain(0x7A6642)),
            ([.top, .badge, .shoulders, .waist, .sleeves], .plain(0xA58D62)),
            ([.patch, .trim], .plain(0x6E5B3A)),
            ([.trousers, .cuffs, .shins], .plain(0x685B43)),
            ([.sockBand], .plain(0x685B43)),
            ([.shoes, .toes], .plain(0x4E3F2B)), ([.laces], .plain(0x7A6642))
        ]),
        outfit(id: "rescue", name: "Rescue", base: copzombieBase, [
            ([.hat], .plain(0x262A30)),
            ([.top, .badge, .shoulders, .waist], Cloth(color: 0xC6B226, pattern: .bands, second: 0x262A30, size: 5.5)),
            ([.sleeves, .patch], .plain(0xC6B226)), ([.trim], .plain(0x262A30)),
            ([.trousers, .cuffs, .shins], .plain(0x25282E)),
            ([.sockBand], .plain(0xC6B226)),
            ([.shoes, .toes], .plain(0x1D1E20)), ([.laces], .plain(0xC6B226))
        ]),
        outfit(id: "blood", name: "Blood Red", base: copzombieBase, [
            ([.hat], .plain(0x5E171C)),
            ([.top, .badge, .shoulders, .waist, .sleeves], .plain(0x751D23)),
            ([.patch, .trim], .plain(0x3D1013)),
            ([.trousers, .cuffs, .shins], .plain(0x221F21)),
            ([.sockBand], .plain(0x5E171C)),
            ([.shoes, .toes], .plain(0x1B191A)), ([.laces], .plain(0x751D23))
        ])
    ]
}
