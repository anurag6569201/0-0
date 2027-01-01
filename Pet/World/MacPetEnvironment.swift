import CoreGraphics

/// Space metadata used by the pet's virtual desktop world.
nonisolated struct MacPetSpace: Codable, Sendable {
    let id: Int
    let uuid: String
    let index: Int
    let label: String
    let type: String
    let display: Int
    let windows: [Int]
    let hasFocus: Bool
    let isVisible: Bool
    let isNativeFullscreen: Bool

    enum CodingKeys: String, CodingKey {
        case id, uuid, index, label, type, display, windows
        case hasFocus = "has-focus"
        case isVisible = "is-visible"
        case isNativeFullscreen = "is-native-fullscreen"
    }
}

nonisolated struct MacPetFrame: Codable, Sendable {
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let h: CGFloat
}

/// Read-only window metadata used for the pet's climbing and collision behavior.
nonisolated struct MacPetWindow: Codable, Sendable {
    let id: Int
    let pid: Int
    let app: String
    let title: String
    let frame: MacPetFrame
    let display: Int
    let space: Int
    let isVisible: Bool
    let isMinimized: Bool
    let isHidden: Bool

    enum CodingKeys: String, CodingKey {
        case id, pid, app, title, frame, display, space
        case isVisible = "is-visible"
        case isMinimized = "is-minimized"
        case isHidden = "is-hidden"
    }
}

/// Small native-only facade for the environmental data the animated pet needs.
final class MacPetEnvironment {
    static let shared = MacPetEnvironment()

    private let spaces = NativeSpacesController.shared

    private init() {}

    #if DEBUG
    /// Stands in for the real windows while filming without a screen.
    nonisolated(unsafe) static var stageWindows: [MacPetWindow]?
    #endif

    func getAllSpaces() -> [MacPetSpace] {
        spaces.getAllSpaces() ?? []
    }

    func getVisibleSpacesMap() -> [Int: Int] {
        spaces.getVisibleSpacesMap() ?? [:]
    }

    func getSpaceTopologySnapshot() -> (
        hardwareIDs: [CGDirectDisplayID],
        visibleSpacesByDisplay: [Int: Int],
        spaceIDsByDisplay: [Int: [Int]],
        focusedDisplayID: Int
    )? {
        spaces.getSpaceTopologySnapshot()
    }

    func getFocusedSpaceInfo() -> (spaceIndex: Int, displayID: Int)? {
        spaces.getFocusedSpaceInfo()
    }

    func getVisibleWindows() -> [MacPetWindow] {
        #if DEBUG
        if let stage = Self.stageWindows { return stage }
        #endif
        return visibleWindows()
    }

    private func visibleWindows() -> [MacPetWindow] {
        (spaces.getAllWindows() ?? []).filter { $0.isVisible && !$0.isMinimized && !$0.isHidden }
    }

    func getWindow(id: Int) -> MacPetWindow? {
        #if DEBUG
        if let stage = Self.stageWindows { return stage.first { $0.id == id } }
        #endif
        return spaces.getWindow(id: id)
    }
}
