import AppKit

/// The apps on this Mac, and pictures of their icons. It reads which apps are in the Dock and nothing else about them.
enum AppIcons {
    /// The apps in the Dock, in the order they have there, followed by the ones that come with every Mac.
    static func inDock() -> [AppSlot] {
        var found: [AppSlot] = []
        func add(_ url: URL) {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != Bundle.main.bundleIdentifier, !found.contains(where: { $0.bundleID == id }) else { return }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            let category = bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
            found.append(AppSlot(bundleID: id, name: name, power: .of(bundleID: id, category: category, name: name)))
        }
        let items = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] ?? []
        for item in items {
            guard let data = (item["tile-data"] as? [String: Any])?["file-data"] as? [String: Any], let text = data["_CFURLString"] as? String,
                  let url = URL(string: text) ?? URL(string: "file://" + (text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")) else { continue }
            add(url)
        }
        for id in ["com.apple.iCal", "com.apple.mail", "com.apple.MobileSMS", "com.apple.Safari", "com.apple.Music", "com.apple.Photos", "com.apple.Maps", "com.apple.Notes", "com.apple.Terminal", "com.apple.FaceTime", "com.apple.finder", "com.apple.Passwords", "com.apple.AppStore"] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { add(url) }
        }
        return found
    }

    /// As many as there are number keys to choose them with.
    static let count = 9

    /// Apps that do different things, as far as there are enough, in the order they have in the Dock.
    static func suggestion(from apps: [AppSlot], shuffled: Bool = false) -> [AppSlot] {
        var left = shuffled ? apps.shuffled() : apps, chosen: [AppSlot] = []
        while chosen.count < count, !left.isEmpty {
            let next = left.firstIndex { app in app.power != .heavy && !chosen.contains { $0.power == app.power } } ?? left.startIndex
            chosen.append(left.remove(at: next))
        }
        return shuffled ? chosen : chosen.sorted { (apps.firstIndex(of: $0) ?? 0) < (apps.firstIndex(of: $1) ?? 0) }
    }

    private static var known: [String: CGImage] = [:]

    /// The icon without the empty margin round it, as a square picture.
    static func picture(of slot: AppSlot) -> CGImage {
        if let picture = known[slot.bundleID] { return picture }
        let side = 384, whole = CGRect(x: 0, y: 0, width: side, height: side)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return KickArtwork.puff() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: slot.bundleID) {
            NSColor(white: 0.94, alpha: 1).setFill()
            whole.fill()
            // Apple's grid leaves about a tenth free on every side.
            let margin = CGFloat(side) * 0.123
            NSWorkspace.shared.icon(forFile: url.path).draw(in: whole.insetBy(dx: -margin, dy: -margin))
        } else {
            NSGradient(starting: NSColor(hue: hue(slot.power), saturation: 0.62, brightness: 0.96, alpha: 1), ending: NSColor(hue: hue(slot.power), saturation: 0.8, brightness: 0.7, alpha: 1))?.draw(in: whole, angle: -90)
            let size = NSImage.SymbolConfiguration(pointSize: CGFloat(side) * 0.46, weight: .semibold).applying(.init(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: slot.power.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(size) {
                symbol.draw(at: CGPoint(x: whole.midX - symbol.size.width / 2, y: whole.midY - symbol.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let picture = context.makeImage() ?? KickArtwork.puff()
        known[slot.bundleID] = picture
        return picture
    }

    private static func hue(_ power: AppPower) -> CGFloat { CGFloat(AppPower.allCases.firstIndex(of: power) ?? 0) / CGFloat(AppPower.allCases.count) }
}

nonisolated extension AppPower {
    var symbol: String {
        switch self {
        case .meeting: "calendar"
        case .inbox: "envelope.fill"
        case .notifications: "bell.badge.fill"
        case .mute: "mic.slash.fill"
        case .tabs: "square.on.square"
        case .bass: "music.note"
        case .flash: "camera.fill"
        case .build: "hammer.fill"
        case .sudo: "terminal.fill"
        case .pin: "mappin"
        case .sticky: "note.text"
        case .trash: "trash.fill"
        case .vault: "lock.fill"
        case .backup: "icloud.fill"
        case .heavy: "app.fill"
        }
    }
}
