import Foundation

/// The parts of the pet that can be painted. The numbers are the ones in `garments.dat`.
nonisolated enum Garment: Int, CaseIterable, Codable, Sendable {
    case hat = 1, hatBadge, top, sleeves, trim, shoulders, badge, patch, waist, trousers, cuffs, shins, socks, sockBand
    case shoes, toes, laces, soles, goggles, lenses, pouch, hair, pins, belt, choker

    static let count = 26
}

/// What a garment is made of. Lengths are in centimetres on the pet.
nonisolated struct Cloth: Codable, Equatable, Sendable {
    enum Pattern: Int, Codable, CaseIterable, Sendable { case plain, bands, sideStripe, plaid, camouflage, denim }

    /// Colours as 0xRRGGBB.
    var color: UInt32
    var pattern = Pattern.plain
    var second: UInt32 = 0
    var third: UInt32 = 0
    var size: Float = 4
    /// Left out altogether. Only for what the pet can take off: the goggles and the pouch.
    var isHidden = false

    static func plain(_ color: UInt32) -> Cloth { Cloth(color: color) }
    static let none = Cloth(color: 0, isHidden: true)
}

/// A set of clothes. Whatever is not mentioned keeps its original look.
nonisolated struct Outfit: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var cloths: [Garment: Cloth] = [:]

    /// `body` covers the badge and the shoulders too, and `trim` the thin edges.
    init(id: String, name: String, _ parts: [(garments: [Garment], cloth: Cloth)] = []) {
        self.id = id
        self.name = name
        for part in parts { for garment in part.garments { cloths[garment] = part.cloth } }
    }
}

nonisolated extension Outfit {
    static let original = Outfit(id: "original", name: "Original")

    static let all: [Outfit] = [
        original,
        Outfit(id: "blackout", name: "Blackout", [
            ([.hat, .hatBadge, .top, .badge, .patch, .sleeves, .shoulders, .waist, .shins], .plain(0x23252A)),
            ([.trousers, .cuffs], .plain(0x2F3238)),
            ([.trim, .belt, .laces, .choker], .plain(0x15161A)),
            ([.socks], .plain(0x1B1C20)), ([.sockBand, .toes], .plain(0x3B3E46)),
            ([.shoes], .plain(0x1E1F23)), ([.soles], .plain(0xD2D2D0)),
            ([.goggles], .plain(0x3A3D44)), ([.lenses], .plain(0xE58A2B)), ([.pouch], .plain(0x3A3C42)), ([.pins], .plain(0x55585F))
        ]),
        Outfit(id: "champion", name: "Champion", [
            ([.trousers, .cuffs], Cloth(color: 0xB3202C, pattern: .sideStripe, second: 0xDAD7D0, size: 1.7)),
            ([.sleeves], Cloth(color: 0xB3202C, pattern: .sideStripe, second: 0xDAD7D0, size: 1.7)),
            ([.top, .badge, .shoulders, .waist], .plain(0xD6D3CC)),
            ([.patch], Cloth(color: 0xB3202C, pattern: .sideStripe, second: 0xDAD7D0, size: 1.7)),
            ([.trim, .hat, .hatBadge, .belt], .plain(0x8E1722)),
            ([.socks], .plain(0xD6D3CC)), ([.sockBand], .plain(0xB3202C)),
            ([.shoes], .plain(0xDAD8D2)), ([.toes, .laces], .plain(0xB3202C)), ([.choker, .pins], .plain(0xC9A24B)),
            ([.goggles, .lenses, .pouch], .none)
        ]),
        Outfit(id: "denim", name: "Denim", [
            ([.trousers, .cuffs, .belt], Cloth(color: 0x3C5A80, pattern: .denim, second: 0x86A3C3)),
            ([.top, .badge], .plain(0xD8D6D0)), ([.sleeves, .patch], Cloth(color: 0x4A6A92, pattern: .denim, second: 0x93AECB)),
            ([.trim], .plain(0x2B3F5C)), ([.hat, .hatBadge], .plain(0xB5602F)),
            ([.socks], .plain(0xD4D1C9)), ([.sockBand], .plain(0xB5602F)),
            ([.shoes], .plain(0xA9764A)), ([.toes], .plain(0x8A5C37)), ([.laces], .plain(0x5E3E26)), ([.soles], .plain(0xD6CFC0)),
            ([.goggles, .lenses], .none), ([.pouch], .plain(0x8A5C37)), ([.choker], .plain(0x2B3F5C))
        ]),
        Outfit(id: "camo", name: "Field", [
            ([.trousers, .cuffs, .belt], Cloth(color: 0x6B6F4B, pattern: .camouflage, second: 0x3F4630, third: 0xA49A73, size: 9)),
            ([.top, .badge, .shoulders, .waist], .plain(0x33372B)), ([.sleeves, .patch], .plain(0x4B5139)),
            ([.trim], .plain(0x23261D)), ([.hat, .hatBadge], .plain(0x3D422F)),
            ([.socks], .plain(0x2A2D24)), ([.sockBand], .plain(0x6B6F4B)),
            ([.shoes], .plain(0xA88B5D)), ([.toes], .plain(0x8D7349)), ([.laces], .plain(0x4E3F28)), ([.soles], .plain(0x3B362C)),
            ([.goggles], .plain(0x2A2C25)), ([.lenses], .plain(0xC9B458)), ([.pouch], .plain(0x4B5139)), ([.choker, .pins], .plain(0x23261D))
        ]),
        Outfit(id: "flannel", name: "Flannel", [
            ([.sleeves, .patch], Cloth(color: 0xA62B2B, pattern: .plaid, second: 0x1C1B1E, third: 0xE9D9B8, size: 7)),
            ([.top, .badge], .plain(0x2A2A2D)), ([.trim], .plain(0x1C1B1E)),
            ([.trousers, .cuffs, .belt], Cloth(color: 0x26282D, pattern: .denim, second: 0x4C5058)),
            ([.hat, .hatBadge], .plain(0x55585E)), ([.socks], .plain(0xD9D3C6)), ([.sockBand], .plain(0xA62B2B)),
            ([.shoes], .plain(0x7A4A2A)), ([.toes], .plain(0x63391F)), ([.laces], .plain(0xD8B46A)), ([.soles], .plain(0x2B2725)),
            ([.goggles, .lenses, .pouch], .none), ([.choker, .pins], .plain(0x1C1B1E))
        ]),
        Outfit(id: "dojo", name: "Dojo", [
            ([.top, .badge, .shoulders, .sleeves, .patch, .trousers, .cuffs, .waist], .plain(0xD8D4CA)),
            ([.belt], .plain(0x17171A)), ([.trim], .plain(0x17171A)), ([.hat, .hatBadge], .plain(0x17171A)),
            ([.socks, .shins], .plain(0xD8D4CA)), ([.sockBand], .plain(0xB3202C)),
            ([.shoes, .toes], .plain(0x1D1D20)), ([.laces], .plain(0xB3202C)), ([.soles], .plain(0xD4D1C9)),
            ([.goggles, .lenses, .pouch], .none), ([.choker, .pins], .plain(0xB3202C))
        ]),
        Outfit(id: "sailor", name: "Harbour", [
            ([.top, .badge, .waist], Cloth(color: 0xD8D6CF, pattern: .bands, second: 0x22365C, size: 3.4)),
            ([.shoulders, .sleeves, .patch], .plain(0x22365C)), ([.trim], .plain(0x18284A)),
            ([.trousers, .cuffs, .belt], .plain(0xCDC5B3)), ([.hat, .hatBadge], .plain(0xC08F26)),
            ([.socks], Cloth(color: 0xD8D6CF, pattern: .bands, second: 0x22365C, size: 3.4)), ([.sockBand], .plain(0x22365C)),
            ([.shoes], .plain(0x22365C)), ([.toes, .soles], .plain(0xD8D6CF)), ([.laces], .plain(0xD8D6CF)),
            ([.goggles, .lenses], .none), ([.pouch], .plain(0xB98A4E)), ([.choker, .pins], .plain(0xC08F26))
        ])
    ]
}
