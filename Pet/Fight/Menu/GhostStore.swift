import AppKit
import Observation
import UniformTypeIdentifiers

/// The ghosts on this Mac: one's own, which grows with every fight, and the ones friends have sent.
@Observable
final class GhostStore {
    static let shared = GhostStore()
    private(set) var mine: Ghost
    private(set) var others: [Ghost] = []
    static let fileType = UTType(exportedAs: "pet.dock-fight.ghost", conformingTo: .json)

    private static var folder: URL { FightStore.ghosts }

    private init() {
        func read(_ url: URL) -> Ghost? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Ghost.self, from: $0) } }
        mine = read(Self.folder.appendingPathComponent("mine.dockghost")) ?? Ghost(name: "You", figure: "jackie", outfit: "original", apps: [], power: .undo, habits: Habits())
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        others = files.filter { $0.lastPathComponent != "mine.dockghost" && $0.pathExtension == "dockghost" }.compactMap(read).sorted { $0.name < $1.name }
    }

    func learn(_ habits: Habits, as corner: FightSetup.Corner) {
        mine.habits = habits
        (mine.figure, mine.outfit, mine.apps, mine.power) = (corner.figure, corner.outfit, corner.apps, corner.power)
        write(mine, "mine")
    }

    func forget() {
        mine.habits = Habits()
        write(mine, "mine")
    }

    func remove(_ ghost: Ghost) {
        others.removeAll { $0.id == ghost.id }
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent("\(ghost.id.uuidString).dockghost"))
    }

    private func write(_ ghost: Ghost, _ name: String) {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(ghost) { try? data.write(to: Self.folder.appendingPathComponent("\(name).dockghost"), options: .atomic) }
    }

    private static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 4)

    /// Saves one's own ghost as a file to send. It asks what to call it, because a friend will see the name.
    func export() {
        let panel = NSSavePanel(), field = NSTextField(string: mine.name == "You" ? "My Ghost" : mine.name), box = NSStackView(views: [NSTextField(labelWithString: "Name:"), field])
        field.widthAnchor.constraint(equalToConstant: 220).isActive = true
        box.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        panel.accessoryView = box
        panel.allowedContentTypes = [Self.fileType]
        panel.nameFieldStringValue = "My Ghost.dockghost"
        panel.level = Self.level
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var ghost = mine
        ghost.id = UUID()
        ghost.name = String(field.stringValue.prefix(24))
        // Only what the apps do is needed, not where they are.
        if let data = try? JSONEncoder().encode(ghost) { try? data.write(to: url, options: .atomic) }
    }

    /// Takes in a ghost from a file. Returns why that did not work.
    func take() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.fileType, .json]
        panel.level = Self.level
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 2_000_000, let data = try? Data(contentsOf: url), var ghost = try? JSONDecoder().decode(Ghost.self, from: data) else { return "That file is not a ghost." }
        guard ghost.habits.isReady else { return "That ghost has not learned enough yet." }
        ghost.id = UUID()
        ghost.name = String(ghost.name.prefix(24))
        if !Figure.all.contains(where: { $0.id == ghost.figure }) { ghost.figure = "ninja" }
        ghost.apps = Array(ghost.apps.prefix(5))
        others.append(ghost)
        write(ghost, ghost.id.uuidString)
        return nil
    }
}
