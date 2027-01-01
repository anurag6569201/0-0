import Foundation

/// What was chosen for the next fight. It is kept from one time to the next.
struct FightSetup: Codable, Equatable {
    enum Mode: String, CaseIterable, Codable, Identifiable {
        case computer, together, watch, arcade, training, ghost, online
        var id: String { rawValue }
        var name: String {
            switch self {
            case .computer: "Computer"
            case .together: "Two Players"
            case .watch: "Watch"
            case .arcade: "Arcade"
            case .training: "Training"
            case .ghost: "Ghost"
            case .online: "Friend"
            }
        }
        var symbol: String {
            switch self {
            case .computer: "desktopcomputer"
            case .together: "person.2.fill"
            case .watch: "eye.fill"
            case .arcade: "trophy.fill"
            case .training: "figure.martial.arts"
            case .ghost: "person.fill.viewfinder"
            case .online: "wifi"
            }
        }
        var summary: String {
            switch self {
            case .computer: "One fight against the computer."
            case .together: "Two people on this Mac, with one keyboard or with controllers."
            case .watch: "Two computer fighters. Sit back."
            case .arcade: "Everyone else, one after the other, and then a boss."
            case .training: "No clock and no end. Try things out."
            case .ghost: "A fighter that plays the way somebody really does."
            case .online: "A friend on their own Mac, with a room code."
            }
        }
        /// Whether the other side is played by somebody at this Mac.
        var hasTwoPeople: Bool { self == .together }
    }

    /// One side of the fight.
    struct Corner: Codable, Equatable {
        var figure: String
        var outfit: String
        var apps: [AppSlot]
        var power: MacPower
        /// The clothes somebody has put together themselves, when those are worn. A friend's Mac does not have them.
        var own: Outfit?
    }

    var mode = Mode.computer
    var corners: [Corner]
    var skill = Brain.Skill.normal
    var wins = 2
    var seconds: Int? = 60
    var hasApps = true
    var hasBans = true
    /// What the other side does in training.
    var dummy = Dummy.stand

    enum Dummy: String, CaseIterable, Codable, Identifiable {
        case stand, guards, ducks, fights
        var id: String { rawValue }
        var name: String {
            switch self {
            case .stand: "Stands"
            case .guards: "Guards"
            case .ducks: "Ducks"
            case .fights: "Fights"
            }
        }
    }

    var rules: Match.Rules { Match.Rules(wins: wins, seconds: mode == .training ? nil : seconds.map(Float.init), isTraining: mode == .training) }

    // MARK: Keeping it

    private static let key = "dockFightSetup"

    /// What was chosen last time, as far as it is still there.
    static func last() -> FightSetup {
        let apps = AppIcons.inDock(), figures = Figure.all.filter(\.isInstalled)
        /// The pet itself on the left, in what it wears, and somebody else on the right.
        func corner(_ index: Int) -> Corner {
            let pet = Wardrobe.shared, figure = index == 0 ? pet.figure : figures.first { $0.id == (pet.figure == .ninja ? "jackie" : "ninja") } ?? .jackie
            var corner = Corner(
                figure: figure.id, outfit: figure.outfits[0].id, apps: AppIcons.suggestion(from: index == 0 ? apps : Array(apps.dropFirst(AppIcons.count) + apps.prefix(AppIcons.count))), power: index == 0 ? .undo : .windowDrop
            )
            if index == 0 { corner.wear(pet.current.id) }
            return corner
        }
        guard var setup = FightStore.read(FightSetup.self, key), setup.corners.count == 2 else {
            return FightSetup(corners: [corner(0), corner(1)])
        }
        for i in 0..<2 {
            if !figures.contains(where: { $0.id == setup.corners[i].figure }) { setup.corners[i] = corner(i) }
            // Fills up what has been removed from this Mac since.
            if setup.corners[i].apps.count != AppIcons.count { setup.corners[i].apps = AppIcons.suggestion(from: apps) }
            // It may have been changed in the wardrobe.
            setup.corners[i].wear(setup.corners[i].outfit)
        }
        return setup
    }

    func keep() { FightStore.keep(self, Self.key) }
}

extension FightSetup.Corner {
    var chosenFigure: Figure { Figure.all.first { $0.id == figure } ?? .jackie }
    var chosenOutfit: Outfit {
        let figure = chosenFigure
        if let own, outfit == own.id { return own }
        return figure.outfits.first { $0.id == outfit } ?? figure.outfits[0]
    }
    /// Everything this character has to wear on this Mac.
    var wardrobe: [Outfit] { chosenFigure.outfits + [Wardrobe.own(of: chosenFigure)].compactMap { $0 } }
    mutating func wear(_ id: String) {
        own = id == Wardrobe.customID ? Wardrobe.own(of: chosenFigure) : nil
        outfit = wardrobe.contains { $0.id == id } ? id : chosenFigure.outfits[0].id
    }
    var loadout: Fighter.Loadout { Fighter.Loadout(slots: apps, power: power) }
}

/// Which keys do what, for both sets.
enum FightKeyStore {
    private static let key = "dockFightKeys"
    static var maps: [KeyMap] {
        get {
            guard let maps = FightStore.read([KeyMap].self, key), maps.count == 2 else { return [.first, .second] }
            return maps
        }
        set { FightStore.keep(newValue, key) }
    }
}
