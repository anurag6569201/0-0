import Foundation

/// Where the game keeps what was chosen, who has won, which key does what, and the ghosts. It all stays on this Mac.
enum FightStore {
    #if DEBUG
    /// A test keeps everything to itself, so it never touches what somebody has really played.
    private static var trial: [String: Data]? = CommandLine.arguments.contains { $0.hasPrefix("--fight-") || $0 == "--menu-stills" } ? [:] : nil
    static var isTrial: Bool { trial != nil }
    #endif

    static func data(_ key: String) -> Data? {
        #if DEBUG
        if let trial { return trial[key] }
        #endif
        return UserDefaults.standard.data(forKey: key)
    }

    static func read<Value: Decodable>(_ type: Value.Type, _ key: String) -> Value? { data(key).flatMap { try? JSONDecoder().decode(type, from: $0) } }

    static func keep(_ value: some Encodable, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        #if DEBUG
        if trial != nil { trial?[key] = data; return }
        #endif
        UserDefaults.standard.set(data, forKey: key)
    }

    static var ghosts: URL {
        #if DEBUG
        if isTrial { return FileManager.default.temporaryDirectory.appendingPathComponent("dock-fight-trial-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true) }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pet/Ghosts", isDirectory: true)
    }
}
